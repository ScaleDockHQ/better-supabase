import type { BlockSqlContext } from "../context.ts";

import { lockTable } from "../shared.ts";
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
export function dryRunCleanup(ctx: BlockSqlContext): string {
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);

  return `
  if v_run.${ctx.col("runs", "dryRun")} then
    delete from ${chunks} x where x.${c("run")} = cancel_import_run.id;
    delete from ${ISSUES(ctx)} i where i."run_id" = cancel_import_run.id;
    delete from ${ctx.table("dryRunKeys")} d where d.${ctx.col("dryRunKeys", "run")} = cancel_import_run.id;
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
    declare: "  v_known jsonb;\n  v_seen text[] := '{}';\n  v_slot text;\n",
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
      if v_slot = any (v_seen) then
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
      v_seen := v_seen || v_slot;`,
  };
}
