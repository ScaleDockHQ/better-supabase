import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { ImportTargetContribution } from "../contributions.ts";

import { sqlString } from "../../core/template.ts";
import { keepForOf } from "../keep-for.ts";
import {
  AUTH_ROLE_SERVICE,
  loadRecord,
  loadRecordUnguarded,
} from "../record-guard.ts";
import { conflict, fail, quotedTable, userGrant } from "../shared.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { importRunGuard } from "./imports-issues.ts";
import { lockModuleTable } from "./over-app.ts";

/** Columns a write changes without changing what the row says. */
const BOOKKEEPING = ["updated_at", "updated_by", "version"] as const;

/** `names.tables.reverts`: one row per run that can be reverted. */
export const REVERT_TABLE = {
  name: "import_reverts",
  app: {},
  optionalTable: true,
  omitUnlessSet: "revert",
  lifecycle: { tenant: "tenant", user: "revertedBy", export: true },
  columns: {
    run: "run_id",
    tenant: "tenant_id",
    status: "status",
    counts: "counts",
    revertedBy: "reverted_by",
    startedAt: "started_at",
    finishedAt: "finished_at",
  },
} as const;

/** `names.tables.changes`: what a run wrote, and what it replaced. */
export const CHANGE_TABLE = {
  name: "import_changes",
  app: {},
  optionalTable: true,
  omitUnlessSet: "revert",
  lifecycle: { tenant: "tenant" },
  columns: {
    id: "id",
    run: "run_id",
    tenant: "tenant_id",
    entity: "entity",
    scope: "scope",
    externalKey: "external_key",
    role: "role",
    subjectType: "subject_type",
    subjectId: "subject_id",
    action: "action",
    before: "before",
    rowHash: "row_hash",
    childrenBefore: "children_before",
    childrenHash: "children_hash",
    record: "record",
    outcome: "outcome",
  },
} as const;

/** How long a run stays revertible, or `undefined` when the option is off. */
const revertKeepOf = (ctx: BlockSqlContext): string | undefined =>
  keepForOf(ctx, "revert", "30 days");

/** The contract entry of `revert_import_run`, when the option is on. */
export function revertContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return revertKeepOf(ctx) === undefined
    ? []
    : [
        {
          name: "revert_import_run",
          args: ["uuid", "integer"],
          returns: "jsonb",
        },
      ];
}

/** The SQL `import_apply_batch` and the other import functions add for it. */
export interface RevertHooks {
  readonly on: boolean;
  /** Assigns a target call to `into` and the rows as they were to `v_before`. */
  call(into: string, expression: string, subjectType: string): string;
  readonly declare: string;
  /** Runs for `v_subject`, before its import record is written. */
  readonly note: string;
  /** Runs in `start_import_run` after the run `v_id` exists. */
  readonly start: string;
  /** Runs in the maintenance job. */
  readonly maintenance: string;
  /** `, 'revert', …` of a run's JSON. */
  json(run: string): string;
}

const OFF: RevertHooks = {
  on: false,
  call: (into, expression) => `${into} := ${expression};`,
  declare: "",
  note: "",
  start: "",
  maintenance: "",
  json: () => "",
};

export function revertHooks(ctx: BlockSqlContext): RevertHooks {
  const keep = revertKeepOf(ctx);

  if (keep === undefined) {
    return OFF;
  }

  const reverts = ctx.table("reverts");
  const changes = ctx.table("changes");
  const runs = ctx.table("runs");
  const v = (column: string): string => ctx.col("reverts", column);
  const g = (column: string): string => ctx.col("changes", column);
  const r = (column: string): string => ctx.col("runs", column);

  return {
    on: true,
    // One query on purpose: import_rows_before is stable, so it reads with the
    // snapshot this query started with and sees the rows before the write.
    call: (into, expression, subjectType) =>
      `select z.o, ${ctx.fn("import_rows_before")}(${subjectType}, z.o) into ${into}, v_before
        from (select ${expression} as o offset 0) z;`,
    declare: "  v_before jsonb := '{}'::jsonb;\n",
    note: `    if not v_run.${r("dryRun")} then
      perform ${ctx.fn("import_note_change")}(v_run_id, v_entity, v_scope, v_key, coalesce(v_subject ->> 'role', 'primary'), coalesce(v_subject ->> 'subjectType', v_subject_type), v_subject ->> 'subjectId', v_before);
    end if;
`,
    start: `  if not coalesce((v_options ->> 'dryRun')::boolean, false) then
    insert into ${reverts} (${v("run")}, ${v("tenant")}) values (v_id, start_import_run.tenant);
  end if;
`,
    maintenance: `  -- What a run replaced is kept for ${keep}; after that it can't be reverted.
  delete from ${changes} x using ${runs} r
  where r.${r("id")} = x.${g("run")} and r.${r("finishedAt")} < now() - interval '${keep}';
  delete from ${reverts} x using ${runs} r
  where r.${r("id")} = x.${v("run")} and x.${v("status")} <> 'reverted' and r.${r("finishedAt")} < now() - interval '${keep}';
`,
    json: (run) =>
      `, 'revert', (select ${revertJson(ctx, "rv")} from ${reverts} rv where rv.${v("run")} = ${run}.${r("id")})`,
  };
}

function revertJson(ctx: BlockSqlContext, row: string): string {
  const v = (column: string): string => ctx.col("reverts", column);

  return `jsonb_build_object('status', ${row}.${v("status")}, 'counts', ${row}.${v("counts")}, 'revertedBy', ${row}.${v("revertedBy")}, 'startedAt', ${row}.${v("startedAt")}, 'finishedAt', ${row}.${v("finishedAt")})`;
}

/**
 * The tables and functions of `options.revert`. A write stores the columns it
 * changed with their old values, and a hash of the row it left. A revert walks
 * the changes backwards and undoes one only while the row still has that hash.
 */
export function revertSql(
  ctx: BlockSqlContext,
  targets: readonly ImportTargetContribution[],
  manage: string,
): string {
  if (revertKeepOf(ctx) === undefined) {
    return "";
  }

  const reverts = ctx.table("reverts");
  const changes = ctx.table("changes");
  const runs = ctx.table("runs");
  const records = ctx.table("records");
  const v = (column: string): string => ctx.col("reverts", column);
  const g = (column: string): string => ctx.col("changes", column);
  const r = (column: string): string => ctx.col("runs", column);
  const x = (column: string): string => ctx.col("records", column);
  const fn = (name: string): string => ctx.fn(name);
  const ignored = `array[${BOOKKEEPING.map((column) => sqlString(ctx.naming.rename(column))).join(", ")}]::text[]`;

  const registry = registeredSubjects(ctx.subjects, ctx.naming);

  const placed = registry.map((subject) => {
    const entry = ctx.subjects[subject.type];

    return {
      type: subject.type,
      relation: subject.qualified,
      at: `${sqlString(subject.qualified)}, ${sqlString(entry?.id ?? "id")}, ${entry?.deletedAt === undefined ? "null" : sqlString(entry.deletedAt)}`,
    };
  });

  const rows = new Set(
    placed.map((row) => `(${sqlString(row.type)}, ${row.at})`),
  );

  // A target's own tables count for a subject type that is no record type; a
  // record type on the same table gives the key and the archive column.
  for (const target of targets) {
    if (placed.some((row) => row.type === target.subjectType)) {
      continue;
    }

    for (const table of [target.table ?? []].flat()) {
      const relation = quotedTable(table);

      const at =
        placed.find((row) => row.relation === relation)?.at ??
        `${sqlString(relation)}, 'id', null`;

      rows.add(`(${sqlString(target.subjectType)}, ${at})`);
    }
  }

  const known =
    rows.size === 0
      ? "select null::text, null::text, null::text, null::text where false"
      : `values ${[...rows].join(",\n    ")}`;

  return `
create table if not exists ${reverts} (
  ${v("run")} uuid primary key,
  ${v("tenant")} ${ctx.idType} not null,
  ${v("status")} text not null default 'available' check (${v("status")} in ('available', 'reverting', 'reverted')),
  ${v("counts")} jsonb not null default '{}'::jsonb,
  ${v("revertedBy")} uuid,
  ${v("startedAt")} timestamptz,
  ${v("finishedAt")} timestamptz
);
create index if not exists ${ctx.naming.rename("import_reverts_tenant_idx")} on ${reverts} (${v("tenant")});
${lockModuleTable(ctx, "reverts")}
-- before holds the columns a write changed with their old values, which can be
-- personal data: no client reads it and maintenance drops it.
create table if not exists ${changes} (
  ${g("id")} bigint generated always as identity primary key,
  ${g("run")} uuid not null,
  ${g("tenant")} ${ctx.idType} not null,
  ${g("entity")} text not null,
  ${g("scope")} text not null default '',
  ${g("externalKey")} text not null,
  ${g("role")} text not null default 'primary',
  ${g("subjectType")} text not null,
  ${g("subjectId")} text not null,
  ${g("action")} text not null check (${g("action")} in ('insert', 'update', 'unknown')),
  ${g("before")} jsonb,
  ${g("rowHash")} text,
  ${g("childrenBefore")} text,
  ${g("childrenHash")} text,
  ${g("record")} jsonb,
  ${g("outcome")} text,
  unique (${g("run")}, ${g("entity")}, ${g("scope")}, ${g("externalKey")}, ${g("role")})
);
create index if not exists ${ctx.naming.rename("import_changes_open_idx")} on ${changes} (${g("run")}, ${g("id")} desc) where ${g("outcome")} is null;
create index if not exists ${ctx.naming.rename("import_changes_tenant_idx")} on ${changes} (${g("tenant")});
${lockModuleTable(ctx, "changes")}

-- Where a subject's row is: the table, its key and the column that archives a
-- row. Without a row in any table of the type it is the type's first table;
-- nothing for a type with no known table.
create or replace function ${fn("import_subject_table")}(subject_type text, subject_id text)
returns table (relation text, key text, key_type text, archived_at text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_at record;
  v_found boolean;
begin
  for v_at in
    select k.relation, k.key, format_type(a.atttypid, a.atttypmod) as key_type, k.archived_at, count(*) over () as tables
    from (${known}) as k(type, relation, key, archived_at)
    join pg_catalog.pg_attribute a on a.attrelid = to_regclass(k.relation) and a.attname = k.key and not a.attisdropped
    where k.type = import_subject_table.subject_type
    order by k.relation
  loop
    v_found := v_at.tables = 1;
    if not v_found then
      execute format('select exists (select 1 from %s t where t.%I = case when pg_input_is_valid($1, %L) then $1::%s end)', v_at.relation, v_at.key, v_at.key_type, v_at.key_type)
        into v_found using coalesce(import_subject_table.subject_id, '');
    end if;
    if v_found or import_subject_table.relation is null then
      relation := v_at.relation;
      key := v_at.key;
      key_type := v_at.key_type;
      archived_at := v_at.archived_at;
    end if;
    exit when v_found;
  end loop;
  if import_subject_table.relation is not null then
    return next;
  end if;
end;
$$;
revoke execute on function ${fn("import_subject_table")}(text, text) from public, anon, authenticated;

-- A subject as { row, hash, children }: the row, a hash of its columns, and a
-- hash of the rows that a delete of it would delete or unlink. Null when the row
-- is gone, { "unknown": true } when the type has no known table.
create or replace function ${fn("import_subject_state")}(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_at record;
  v_valid boolean;
  v_row jsonb;
  v_link record;
  v_hash text;
  v_children text := '';
begin
  select * into v_at from ${fn("import_subject_table")}(import_subject_state.subject_type, import_subject_state.subject_id);
  if v_at.relation is null then
    return jsonb_build_object('unknown', true);
  end if;
  -- Dynamic, because pg_input_is_valid keeps the type of its first call when
  -- plpgsql passes the type as a variable.
  execute format('select pg_input_is_valid($1, %L)', v_at.key_type) into v_valid
    using coalesce(import_subject_state.subject_id, '');
  if not v_valid then
    return null;
  end if;
  execute format('select to_jsonb(t) from %s t where t.%I = $1::%s', v_at.relation, v_at.key, v_at.key_type)
    into v_row using import_subject_state.subject_id;
  if v_row is null then
    return null;
  end if;
  for v_link in
    select con.conrelid::regclass::text as child,
      (select string_agg(format('c.%I = p.%I', ca.attname, pa.attname), ' and ' order by k.n)
        from unnest(con.conkey, con.confkey) with ordinality as k(child, parent, n)
        join pg_catalog.pg_attribute ca on ca.attrelid = con.conrelid and ca.attnum = k.child
        join pg_catalog.pg_attribute pa on pa.attrelid = con.confrelid and pa.attnum = k.parent) as matched
    from pg_catalog.pg_constraint con
    where con.contype = 'f' and con.confrelid = to_regclass(v_at.relation) and con.confdeltype in ('c', 'n', 'd')
      and con.conparentid = 0
    order by 1, 2
  loop
    execute format('select string_agg(h, '''' order by h) from (select md5((to_jsonb(c) - $2)::text) as h from %s c join %s p on %s where p.%I = $1::%s) s',
      v_link.child, v_at.relation, v_link.matched, v_at.key, v_at.key_type)
      into v_hash using import_subject_state.subject_id, ${ignored};
    v_children := v_children || coalesce(v_link.child || v_hash, '');
  end loop;
  return jsonb_build_object('row', v_row, 'hash', md5((v_row - ${ignored})::text), 'children', md5(v_children));
end;
$$;
revoke execute on function ${fn("import_subject_state")}(text, text) from public, anon, authenticated;

-- The subjects of a target's answer as they were when the calling query
-- started, keyed by type and id. A row the target created is missing.
create or replace function ${fn("import_rows_before")}(subject_type text, answer jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(s.type || '/' || s.id, s.state) filter (where s.state is not null), '{}'::jsonb)
  from (
    select distinct on (n.type, n.id) n.type, n.id, ${fn("import_subject_state")}(n.type, n.id) as state
    from (
      select coalesce(f.value ->> 'subjectType', import_rows_before.subject_type) as type, f.value ->> 'subjectId' as id
      from jsonb_array_elements(case jsonb_typeof(import_rows_before.answer) when 'array' then import_rows_before.answer else jsonb_build_array(import_rows_before.answer) end) e
      cross join lateral jsonb_array_elements(case jsonb_typeof(e.value) when 'array' then e.value else jsonb_build_array(e.value) end) f
      where jsonb_typeof(f.value) = 'object'
    ) n
    where n.id is not null
  ) s
$$;
revoke execute on function ${fn("import_rows_before")}(text, jsonb) from public, anon, authenticated;

-- Stores what one write did to a subject. A key the run writes twice keeps what
-- was there before the first write.
create or replace function ${fn("import_note_change")}(run uuid, entity text, scope text, key text, role text, subject_type text, subject_id text, before jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old jsonb := import_note_change.before -> (import_note_change.subject_type || '/' || import_note_change.subject_id);
  v_now jsonb := ${fn("import_subject_state")}(import_note_change.subject_type, import_note_change.subject_id);
  v_record jsonb;
begin
  if import_note_change.subject_id is null then
    return;
  end if;
  select to_jsonb(x) into v_record from ${records} x join ${runs} r on r.${r("id")} = import_note_change.run
  where x.${x("tenant")} = r.${r("tenant")} and x.${x("source")} = r.${r("source")} and x.${x("scope")} = import_note_change.scope
    and x.${x("entity")} = import_note_change.entity and x.${x("externalKey")} = import_note_change.key and x.${x("role")} = import_note_change.role;
  insert into ${changes} as g (${g("run")}, ${g("tenant")}, ${g("entity")}, ${g("scope")}, ${g("externalKey")}, ${g("role")}, ${g("subjectType")}, ${g("subjectId")}, ${g("action")}, ${g("before")}, ${g("rowHash")}, ${g("childrenBefore")}, ${g("childrenHash")}, ${g("record")})
  select import_note_change.run, r.${r("tenant")}, import_note_change.entity, import_note_change.scope, import_note_change.key, import_note_change.role, import_note_change.subject_type, import_note_change.subject_id,
    case when v_now is null or v_now ? 'unknown' then 'unknown' when v_old is null then 'insert' else 'update' end,
    (select jsonb_object_agg(o.key, o.value) from jsonb_each(v_old -> 'row') o
      where o.value is distinct from v_now -> 'row' -> o.key and o.key <> all (${ignored})),
    v_now ->> 'hash', v_old ->> 'children', v_now ->> 'children', v_record
  from ${runs} r where r.${r("id")} = import_note_change.run
  on conflict (${g("run")}, ${g("entity")}, ${g("scope")}, ${g("externalKey")}, ${g("role")}) do update set
    ${g("before")} = case when g.${g("action")} = 'update' then coalesce(excluded.${g("before")}, '{}'::jsonb) || coalesce(g.${g("before")}, '{}'::jsonb) end,
    ${g("action")} = case when g.${g("subjectId")} = excluded.${g("subjectId")} and excluded.${g("action")} <> 'unknown' then g.${g("action")} else 'unknown' end,
    ${g("rowHash")} = excluded.${g("rowHash")},
    ${g("childrenHash")} = excluded.${g("childrenHash")};
end;
$$;
revoke execute on function ${fn("import_note_change")}(uuid, text, text, text, text, text, text, jsonb) from public, anon, authenticated;

-- Undoes one change and returns what came of it: removed, archived, restored,
-- unchanged, or a conflict code. Raises when the database refuses the write.
create or replace function ${fn("import_revert_change")}(change bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${changes};
  v_at record;
  v_now jsonb;
  v_columns text;
  v_outcome text;
  v_count integer;
begin
  select * into v_row from ${changes} g where g.${g("id")} = import_revert_change.change;
  select * into v_at from ${fn("import_subject_table")}(v_row.${g("subjectType")}, v_row.${g("subjectId")});
  if v_row.${g("action")} = 'unknown' or v_at.relation is null then
    return 'IMPORT_REVERT_UNSUPPORTED';
  end if;
  execute format('select 1 from %s t where t.%I = $1::%s for update', v_at.relation, v_at.key, v_at.key_type)
    using v_row.${g("subjectId")};
  v_now := ${fn("import_subject_state")}(v_row.${g("subjectType")}, v_row.${g("subjectId")});
  if v_now is null then
    v_outcome := 'unchanged';
  elsif v_row.${g("action")} = 'update' and not exists (
      select 1 from jsonb_each(v_row.${g("before")}) o where o.value is distinct from v_now -> 'row' -> o.key)
    and v_row.${g("childrenBefore")} = v_now ->> 'children' then
    -- Nothing to put back: the write changed nothing, or it is undone already.
    v_outcome := 'unchanged';
  elsif v_now ->> 'hash' is distinct from v_row.${g("rowHash")} then
    return 'IMPORT_REVERT_CHANGED';
  elsif v_row.${g("action")} = 'insert' and v_at.archived_at is not null then
    execute format('update %s t set %I = now() where t.%I = $1::%s', v_at.relation, v_at.archived_at, v_at.key, v_at.key_type)
      using v_row.${g("subjectId")};
    get diagnostics v_count = row_count;
    v_outcome := 'archived';
  elsif v_row.${g("action")} = 'insert' then
    if v_now ->> 'children' is distinct from v_row.${g("childrenHash")} then
      return 'IMPORT_REVERT_LINKED';
    end if;
    execute format('delete from %s t where t.%I = $1::%s', v_at.relation, v_at.key, v_at.key_type)
      using v_row.${g("subjectId")};
    get diagnostics v_count = row_count;
    v_outcome := 'removed';
  elsif v_row.${g("childrenBefore")} is distinct from v_row.${g("childrenHash")} then
    -- The write also changed rows that belong to the subject. Putting back only
    -- the subject would leave the two out of step.
    return 'IMPORT_REVERT_UNSUPPORTED';
  else
    select string_agg(format('%I', a.attname), ', ' order by a.attnum) into v_columns
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_at.relation) and a.attnum > 0 and not a.attisdropped
      and a.attgenerated = '' and a.attidentity <> 'a' and v_row.${g("before")} ? a.attname::text;
    if v_columns is not null then
      execute format('update %1$s t set (%2$s) = (select %2$s from jsonb_populate_record(null::%1$s, $2)) where t.%3$I = $1::%4$s',
        v_at.relation, v_columns, v_at.key, v_at.key_type)
        using v_row.${g("subjectId")}, v_row.${g("before")};
      get diagnostics v_count = row_count;
    end if;
    v_outcome := 'restored';
  end if;
  if v_count = 0 then
    return 'IMPORT_REVERT_REFUSED';
  end if;

  -- The record map goes back too, so the next run of the source treats the key
  -- as it did before this run.
  if v_row.${g("record")} is null then
    delete from ${records} x using ${runs} r
    where r.${r("id")} = v_row.${g("run")} and x.${x("tenant")} = r.${r("tenant")} and x.${x("source")} = r.${r("source")}
      and x.${x("scope")} = v_row.${g("scope")} and x.${x("entity")} = v_row.${g("entity")} and x.${x("externalKey")} = v_row.${g("externalKey")}
      and x.${x("role")} = v_row.${g("role")} and x.${x("subjectId")} = v_row.${g("subjectId")};
  else
    update ${records} x set (${x("subjectType")}, ${x("subjectId")}, ${x("contentHash")}, ${x("ownedHash")}, ${x("sourceUpdatedAt")}, ${x("subjectUpdatedAt")}) = (
      select o.${x("subjectType")}, o.${x("subjectId")}, o.${x("contentHash")}, o.${x("ownedHash")}, o.${x("sourceUpdatedAt")}, clock_timestamp()
      from jsonb_populate_record(null::${records}, v_row.${g("record")}) o)
    where x.${x("id")} = (v_row.${g("record")} ->> '${x("id").replaceAll('"', "")}')::uuid;
  end if;
  return v_outcome;
end;
$$;
revoke execute on function ${fn("import_revert_change")}(bigint) from public, anon, authenticated;

-- Reverts a finished run, newest write first, batch_size changes per call: call
-- it until status is reverted. Rows the run created are archived when their
-- record type has an archive column and deleted otherwise, rows it updated get
-- their old values back. A row that changed since, has rows linked to it since,
-- or can't be put back stays as it is and becomes a conflict of the run. A
-- reverted run answers the same again. Needs imports.manage.
-- @bsb-human-only
create or replace function ${fn("revert_import_run")}(id uuid, batch_size integer default 500)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run ${runs};
  v_revert ${reverts};
  v_change record;
  v_outcome text;
  v_count text;
  v_message text;
begin
  ${loadRecord(
    `select * into v_run from ${runs} r where r.${r("id")} = revert_import_run.id for update;`,
    fail("IMPORT_NOT_FOUND", "import not found", "P0002"),
    importRunGuard(ctx, {
      tenant: `v_run.${r("tenant")}`,
      manage,
      service: AUTH_ROLE_SERVICE,
      forbidden: "not allowed to revert this import",
    }),
  )}
  ${loadRecordUnguarded(
    `select * into v_revert from ${reverts} v where v.${v("run")} = v_run.${r("id")} for update;`,
    conflict(
      "IMPORT_REVERT_UNAVAILABLE",
      "this import can't be reverted: it was a dry run, ran before revert was on, or is too old",
    ),
    "parent record",
  )}
  if v_run.${r("status")} in ('pending', 'running') then
    ${conflict("IMPORT_RUN_ACTIVE", "the import is still running; cancel it first")}
  end if;
  if v_revert.${v("status")} = 'available' and not exists (select 1 from ${changes} g where g.${g("run")} = v_run.${r("id")})
    and exists (
      select 1 from jsonb_each(v_run.${r("counts")}) c
      where coalesce((c.value ->> 'inserted')::integer, 0) + coalesce((c.value ->> 'updated')::integer, 0) > 0
    ) then
    ${conflict("IMPORT_REVERT_UNAVAILABLE", "this import wrote its rows itself, so there is nothing recorded to revert")}
  end if;
  if v_revert.${v("status")} <> 'reverted' then
    if exists (
      select 1 from ${runs} r
      where r.${r("tenant")} = v_run.${r("tenant")} and r.${r("source")} = v_run.${r("source")} and r.${r("status")} in ('pending', 'running')
    ) then
      ${conflict("IMPORT_RUN_ACTIVE", "another import of this source is pending or running")}
    end if;
    for v_change in
      select g.* from ${changes} g
      where g.${g("run")} = v_run.${r("id")} and g.${g("outcome")} is null
      order by g.${g("id")} desc
      limit least(greatest(coalesce(revert_import_run.batch_size, 500), 1), 5000)
    loop
      v_message := 'the row changed after the import, so it was left as it is';
      begin
        v_outcome := ${fn("import_revert_change")}(v_change.${g("id")});
        if v_outcome = 'IMPORT_REVERT_LINKED' then
          v_message := 'other rows were linked to this one after the import';
        elsif v_outcome = 'IMPORT_REVERT_UNSUPPORTED' then
          v_message := 'this kind of change can''t be undone automatically';
        elsif v_outcome = 'IMPORT_REVERT_REFUSED' then
          v_message := 'the database kept the row as it is';
        end if;
      exception
        when query_canceled or admin_shutdown then
          raise;
        when others then
          v_outcome := 'IMPORT_REVERT_REFUSED';
          get stacked diagnostics v_message = message_text;
      end;
      if v_outcome like 'IMPORT%' then
        perform ${fn("import_note_issue")}(v_run.${r("id")}, v_change.${g("entity")}, v_change.${g("externalKey")}, 'conflict', v_outcome, v_message);
      end if;
      update ${changes} g set ${g("outcome")} = v_outcome, ${g("before")} = null where g.${g("id")} = v_change.${g("id")};
      v_count := case when v_outcome like 'IMPORT%' then 'conflicted' else v_outcome end;
      v_revert.${v("counts")} := jsonb_set(v_revert.${v("counts")}, array[v_count], to_jsonb(coalesce((v_revert.${v("counts")} ->> v_count)::integer, 0) + 1));
    end loop;
    v_revert.${v("status")} := case when exists (
      select 1 from ${changes} g where g.${g("run")} = v_run.${r("id")} and g.${g("outcome")} is null
    ) then 'reverting' else 'reverted' end;
    update ${reverts} v set ${v("status")} = v_revert.${v("status")}, ${v("counts")} = v_revert.${v("counts")},
      ${v("revertedBy")} = coalesce(v.${v("revertedBy")}, auth.uid()), ${v("startedAt")} = coalesce(v.${v("startedAt")}, now()),
      ${v("finishedAt")} = case v_revert.${v("status")} when 'reverted' then now() end
    where v.${v("run")} = v_run.${r("id")}
    returning * into v_revert;
    if v_revert.${v("status")} = 'reverted' then
      ${ctx.record({
        type: "import.reverted",
        payload: `jsonb_build_object('organizationId', v_run.${r("tenant")}, 'id', v_run.${r("id")}, 'counts', v_revert.${v("counts")})`,
        subject: `'imports/' || v_run.${r("id")}::text`,
        tenant: `v_run.${r("tenant")}`,
        audit: {
          category: "data",
          targetType: "import",
          recordId: `v_run.${r("id")}::text`,
          targetLabel: `v_run.${r("source")}`,
          summary: "'Reverted an import'",
        },
      })}
    end if;
  end if;
  return ${revertJson(ctx, "v_revert")};
end;
$$;
${userGrant(`${fn("revert_import_run")}(uuid, integer)`)}
`;
}
