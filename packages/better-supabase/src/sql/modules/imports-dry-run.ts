import type { BlockSqlContext } from "../context.ts";

import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import { conflict, fail, lockTable, serviceGrant } from "../shared.ts";
import { ISSUES } from "./imports-issues.ts";

/**
 * The key map of a dry run: what each key would do (`create`, `update`,
 * `unchanged`, `conflict` or `error`) and its subject, kept outside the batch's
 * rolled-back subtransaction so a later entity of the same run can
 * `import_resolve` it. `finish_import_run` and `cancel_import_run` delete it.
 */
export function dryRunKeysTable(ctx: BlockSqlContext): string {
  const table = ctx.table("dryRunKeys");
  const k = (column: string): string => ctx.col("dryRunKeys", column);

  return `
create table if not exists ${table} (
  ${k("run")} uuid not null,
  ${k("tenant")} ${ctx.idType} not null,
  ${k("entity")} text not null,
  ${k("scope")} text not null default '',
  ${k("externalKey")} text not null,
  ${k("action")} text not null,
  ${k("subjectType")} text,
  ${k("subjectId")} text,
  ${k("createdAt")} timestamptz not null default now(),
  primary key (${k("run")}, ${k("entity")}, ${k("scope")}, ${k("externalKey")}),
  constraint import_dry_run_keys_action check (${k("action")} in ('create', 'update', 'unchanged', 'conflict', 'error'))
);
create index if not exists import_dry_run_keys_tenant_idx on ${table} (${k("tenant")});
${lockTable(table)}
`;
}

/**
 * The records of a dry-run batch's keys before it writes: key slot to content
 * hash and subject, so the map can tell a created key from an updated or
 * unchanged one and keeps the subject the key already had.
 */
export function dryRunBefore(ctx: BlockSqlContext): string {
  const records = ctx.table("records");
  const x = (column: string): string => ctx.col("records", column);
  const r = (column: string): string => ctx.col("runs", column);

  return `v_before := coalesce((
      select jsonb_object_agg(k.${x("scope")} || chr(31) || k.${x("externalKey")}, jsonb_build_object('hash', coalesce(k.${x("contentHash")}, ''), 'subjectId', k.${x("subjectId")}))
      from ${records} k
      where k.${x("tenant")} = v_run.${r("tenant")} and k.${x("source")} = v_run.${r("source")}
        and k.${x("entity")} = v_entity and k.${x("role")} = 'primary'
        and (k.${x("scope")}, k.${x("externalKey")}) in (
          select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(import_upsert_batch.items) e
        )
    ), '{}'::jsonb);`;
}

/**
 * What each key of a dry-run batch did, read inside the subtransaction before
 * it rolls back: its issues, and its record against the one before the batch. A
 * created key's subject id is the one the rolled-back write produced.
 */
export function dryRunMap(ctx: BlockSqlContext): string {
  const records = ctx.table("records");
  const x = (column: string): string => ctx.col("records", column);
  const r = (column: string): string => ctx.col("runs", column);

  const issue = (kind: string): string =>
    `exists (select 1 from ${ISSUES(ctx)} s where s."run_id" = v_run_id and s."entity" = v_entity and s."key" = i.key and s."kind" = '${kind}')`;

  return `v_keys := coalesce((
        select jsonb_agg(jsonb_build_object(
          'key', i.key,
          'scope', i.scope,
          'action', case
            when ${issue("error")} then 'error'
            when ${issue("conflict")} then 'conflict'
            when m.${x("id")} is null then 'error'
            when not (v_before ? (i.scope || chr(31) || i.key)) then 'create'
            when v_before -> (i.scope || chr(31) || i.key) ->> 'hash' is distinct from coalesce(m.${x("contentHash")}, '') then 'update'
            else 'unchanged'
          end,
          'subjectType', m.${x("subjectType")},
          'subjectId', coalesce(v_before -> (i.scope || chr(31) || i.key) ->> 'subjectId', m.${x("subjectId")})
        ) order by i.key, i.scope)
        from (
          select distinct coalesce(e.value ->> 'scope', '') as scope, e.value ->> 'key' as key
          from jsonb_array_elements(import_upsert_batch.items) e
          where coalesce(e.value ->> 'key', '') <> ''
        ) i
        left join ${records} m on m.${x("tenant")} = v_run.${r("tenant")} and m.${x("source")} = v_run.${r("source")}
          and m.${x("entity")} = v_entity and m.${x("role")} = 'primary'
          and m.${x("scope")} = i.scope and m.${x("externalKey")} = i.key
      ), '[]'::jsonb);`;
}

/** Keeps a dry-run batch's key map after the rollback and adds it to the reply. */
export function dryRunKeep(ctx: BlockSqlContext): string {
  const table = ctx.table("dryRunKeys");
  const k = (column: string): string => ctx.col("dryRunKeys", column);
  const r = (column: string): string => ctx.col("runs", column);

  return `
    insert into ${table} (${k("run")}, ${k("tenant")}, ${k("entity")}, ${k("scope")}, ${k("externalKey")}, ${k("action")}, ${k("subjectType")}, ${k("subjectId")})
    select v_run_id, v_run.${r("tenant")}, v_entity, m.scope, m.key, m.action, m."subjectType", m."subjectId"
    from jsonb_to_recordset(v_keys) as m(key text, scope text, action text, "subjectType" text, "subjectId" text)
    on conflict (${k("run")}, ${k("entity")}, ${k("scope")}, ${k("externalKey")}) do update
      set ${k("action")} = excluded.${k("action")}, ${k("subjectType")} = excluded.${k("subjectType")}, ${k("subjectId")} = excluded.${k("subjectId")};
    v_result := v_result || jsonb_build_object('keys', v_keys);`;
}

/**
 * The dry-run key map's entry for an \`import_resolve\` key \`q\`, ahead of the
 * records: a key the dry run would create resolves to its placeholder subject.
 */
export function dryRunResolve(ctx: BlockSqlContext): string {
  const k = (column: string): string => ctx.col("dryRunKeys", column);
  const r = (column: string): string => ctx.col("runs", column);

  const x = (column: string): string => ctx.col("records", column);

  return `select d.${k("subjectType")} as ${x("subjectType")}, d.${k("subjectId")} as ${x("subjectId")}, 0 as preference
      from ${ctx.table("dryRunKeys")} d
      where v_run.${r("dryRun")} and d.${k("run")} = import_resolve.run and d.${k("entity")} = import_resolve.entity
        and d.${k("externalKey")} = q.key and d.${k("scope")} = q.scope and q.role = 'primary'
        and d.${k("action")} <> 'error' and d.${k("subjectId")} is not null`;
}

/**
 * Re-records what a dry-run batch found. The batch ran in a subtransaction it
 * rolled back, which took its issue rows with it, so the report keeps them from
 * the result instead.
 */
export function dryRunIssues(ctx: BlockSqlContext): string {
  const note = ctx.fn("import_note_issue");

  return `
  if v_run.${ctx.col("runs", "dryRun")} then
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'conflictKeys', '[]'::jsonb)) e loop
      perform ${note}(v_run_id, v_entity, v_row #>> '{}', 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
    end loop;
    for v_row in select e.value from jsonb_array_elements(coalesce(v_result -> 'errors', '[]'::jsonb)) e loop
      perform ${note}(v_run_id, v_entity, v_row ->> 'key', 'error', coalesce(nullif(v_row ->> 'code', ''), 'IMPORT_ITEM_INVALID'), coalesce(v_row ->> 'message', ''));
    end loop;
    perform ${ctx.fn("import_note_warnings")}(v_run_id, v_entity, v_result -> 'warnings');
  end if;`;
}

/** What canceling a dry run removes: its chunks, its issues and its key map. */
export function dryRunCleanup(
  ctx: BlockSqlContext,
  run = "v_run",
  id = "cancel_import_run.id",
): string {
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);

  return `
  if ${run}.${ctx.col("runs", "dryRun")} then
    delete from ${chunks} x where x.${c("run")} = ${id};
    delete from ${ISSUES(ctx)} i where i."run_id" = ${id};
    delete from ${ctx.table("dryRunKeys")} d where d.${ctx.col("dryRunKeys", "run")} = ${id};
  end if;`;
}

/**
 * Reads the import records of every item of a batch in one query, so the loop
 * looks each one up in memory. A key that appears twice in the batch is read
 * live the second time, because the first write changed its record.
 */
export function recordPrefetch(
  ctx: BlockSqlContext,
  records: string,
): {
  readonly declare: string;
  readonly load: string;
  readonly lookup: string;
} {
  const x = (column: string): string => ctx.col("records", column);
  const r = (column: string): string => ctx.col("runs", column);

  return {
    declare:
      "  v_known jsonb;\n  v_seen jsonb := '{}'::jsonb;\n  v_slot text;\n",
    load: `v_known := coalesce((
    select jsonb_object_agg(k.${x("scope")} || chr(31) || k.${x("externalKey")}, to_jsonb(k))
    from ${records} k
    where k.${x("tenant")} = v_run.${r("tenant")} and k.${x("source")} = v_run.${r("source")}
      and k.${x("entity")} = v_entity and k.${x("role")} = 'primary'
      and (k.${x("scope")}, k.${x("externalKey")}) in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);`,
    lookup: `v_slot := v_scope || chr(31) || v_key;
      if v_seen ? v_slot then
        select * into v_rec from ${records} x
        where x.${x("tenant")} = v_run.${r("tenant")} and x.${x("source")} = v_run.${r("source")} and x.${x("scope")} = v_scope
          and x.${x("entity")} = v_entity and x.${x("externalKey")} = v_key and x.${x("role")} = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::${records}, v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || jsonb_build_object(v_slot, true);`,
  };
}

/**
 * `process_import_dry_run(run)`: writes every pending stored chunk of a dry run
 * in wave order inside one subtransaction, each chunk in its own savepoint, and
 * rolls the whole subtransaction back at the end. A later entity sees the rows
 * an earlier entity wrote, so its foreign keys and refs resolve as they would
 * in the real run. After the rollback it keeps what each chunk found: the key
 * map, the issues, the counts and the chunk's result.
 */
export function dryRunProcess(
  ctx: BlockSqlContext,
  runs: string,
  mergeCounts: string,
): string {
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);
  const r = (column: string): string => ctx.col("runs", column);
  const fn = (name: string): string => ctx.fn(name);

  return `
-- Writes every pending chunk of a dry run in one transaction and rolls it back
-- at the end, so a later entity resolves the rows an earlier one would create
-- (ADR 1294). Store all chunks first; the call is as long as the whole import.
-- It locks the run and its chunks for the whole call, so a second call waits
-- and a queue worker's process_import_chunk skips them; don't also enqueue the
-- chunks of a dry run.
create or replace function ${fn("process_import_dry_run")}(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run_id uuid := process_import_dry_run.run;
  v_run ${runs};
  v_entity text;
  v_chunk record;
  v_result jsonb;
  v_keys jsonb;
  v_row jsonb;
  v_entry jsonb;
  v_found jsonb := '[]'::jsonb;
  v_message text;
  v_hint text;
  v_processed integer := 0;
  v_failed integer := 0;
  v_previous text := coalesce(current_setting('better_supabase.import_dry_run_hold', true), '');
begin
  ${loadRecordUnguarded(`select * into v_run from ${runs} r where r.${r("id")} = v_run_id for update;`, fail("IMPORT_NOT_FOUND", "import not found", "P0002"), "service caller")}
  if not v_run.${r("dryRun")} then
    ${fail("IMPORT_NOT_DRY_RUN", "only a dry run writes its chunks in one rolled-back transaction", "22023")}
  end if;
  if v_run.${r("status")} <> 'running' then
    ${conflict("IMPORT_RUN_NOT_RUNNING", "the import is not running")}
  end if;

  -- A chunk a worker claimed within the default lease is still being written
  -- in another transaction, so its rows would be missing here.
  if exists (
    select 1 from ${chunks} x
    where x.${c("run")} = v_run_id and x.${c("status")} = 'claimed'
      and x.${c("claimedAt")} >= now() - interval '300 seconds'
  ) then
    ${conflict("IMPORT_DRY_RUN_BUSY", "a worker holds a chunk of this dry run; process a dry run with process_import_dry_run only")}
  end if;
  -- Locked outside the rolled-back block, so the locks outlive its rollback.
  perform 1 from ${chunks} x
  where x.${c("run")} = v_run_id and x.${c("status")} in ('pending', 'claimed') and x.${c("items")} is not null
  for update;

  perform set_config('better_supabase.import_dry_run_hold', v_run_id::text, true);
  begin
    for v_chunk in
      select x.${c("entity")} as entity, x.${c("chunk")} as chunk
      from ${chunks} x
      left join lateral (
        select w.n from jsonb_array_elements(case when jsonb_typeof(v_run.${r("plan")} -> 'waves') = 'array' then v_run.${r("plan")} -> 'waves' else '[]'::jsonb end) with ordinality as w(wave, n)
        where w.wave ? x.${c("entity")}
        limit 1
      ) wave on true
      left join lateral (
        select min(o.${c("createdAt")}) as first_at from ${chunks} o
        where o.${c("run")} = v_run_id and o.${c("entity")} = x.${c("entity")}
      ) staged on true
      where x.${c("run")} = v_run_id and x.${c("status")} = 'pending' and x.${c("items")} is not null
      order by wave.n nulls last, staged.first_at, x.${c("entity")}, x.${c("chunk")}
    loop
      begin
        v_result := ${fn("process_import_chunk")}(v_run_id, v_chunk.entity, v_chunk.chunk);
        v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'result', v_result));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        -- A chunk whose earlier wave failed stays pending.
        if v_hint is distinct from 'IMPORT_DEPENDENCY_OPEN' then
          v_found := v_found || jsonb_build_array(jsonb_build_object('entity', v_chunk.entity, 'chunk', v_chunk.chunk, 'failed', true, 'message', v_message));
        end if;
      end;
    end loop;
    raise exception 'dry run' using errcode = 'BSDRY';
  exception when sqlstate 'BSDRY' then
    null;
  end;
  perform set_config('better_supabase.import_dry_run_hold', v_previous, true);

  for v_entry in select e.value from jsonb_array_elements(v_found) e loop
    v_entity := v_entry ->> 'entity';
    if coalesce((v_entry ->> 'failed')::boolean, false) then
      perform ${fn("fail_import_chunk")}(v_run_id, v_entity, (v_entry ->> 'chunk')::integer, v_entry ->> 'message');
      v_failed := v_failed + 1;
      continue;
    end if;
    v_result := v_entry -> 'result';
    if coalesce((v_result ->> 'skipped')::boolean, false) then
      continue;
    end if;
    v_keys := coalesce(v_result -> 'keys', '[]'::jsonb);
    v_result := v_result - 'keys';
    ${requireTouched(
      `update ${chunks} x set ${c("status")} = 'done', ${c("doneAt")} = now(), ${c("result")} = v_result, ${c("items")} = null, ${c("claimedAt")} = null
    where x.${c("run")} = v_run_id and x.${c("entity")} = v_entity and x.${c("chunk")} = (v_entry ->> 'chunk')::integer
      and x.${c("status")} in ('pending', 'claimed');`,
      `continue;`,
      4,
    )}
    ${dryRunKeep(ctx)}
${dryRunIssues(ctx)}
    ${mergeCounts}
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'failed', v_failed,
    'counts', (select r.${r("counts")} from ${runs} r where r.${r("id")} = v_run_id));
end;
$$;
${serviceGrant(`${fn("process_import_dry_run")}(uuid)`)}
`;
}
