import type { ManifestTable } from "../block-manifest.ts";
import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { BLOCK_MANIFESTS } from "../block-manifest-sql.ts";
import { manifestTables } from "../block-manifest.ts";
import { fail, lockTable, quotedTable, raise, splitTable } from "../shared.ts";
import { subjectIdMatches } from "../subjects.ts";
import { omitPatternOf, SECRET_COLUMNS } from "./data-lifecycle-secrets.ts";

/** Whether the exports table has the columns a record export writes. */
export function subjectExportsOn(ctx: BlockSqlContext): boolean {
  return ctx.has("exports", "subjectType") && ctx.has("exports", "subjectId");
}

/**
 * The record columns of an owned exports table and the one check that ties each
 * subject to its columns.
 */
export function recordColumnsSql(ctx: BlockSqlContext): string {
  if (!ctx.owns("exports")) {
    return "";
  }

  const e = ctx.table("exports");
  const ce = (logical: string): string => ctx.col("exports", logical);
  const name = ctx.tableName("exports").name;

  const check = sqlIdent(`bsb_${name}_subject`);
  const records = subjectExportsOn(ctx);

  const unset = records
    ? ` and ${ce("subjectType")} is null and ${ce("subjectId")} is null`
    : "";

  const columns = records
    ? `alter table ${e} add column if not exists ${ce("subjectType")} text;
alter table ${e} add column if not exists ${ce("subjectId")} text;
`
    : "";

  const record = records
    ? `
  when 'record' then ${ce("subjectType")} is not null and ${ce("subjectId")} is not null and ${ce("user")} is null`
    : "";

  const formatted = ctx.has("exports", "format");

  const formatColumn = formatted
    ? `alter table ${e} add column if not exists ${ce("format")} text;
`
    : "";

  const formatCheck = formatted
    ? `alter table ${e} drop constraint if exists ${sqlIdent(`bsb_${name}_format`)};
alter table ${e} add constraint ${sqlIdent(`bsb_${name}_format`)} check (${ce("format")} is null or ${ce("format")} in ('ndjson', 'csv'));
`
    : "";

  const index = records
    ? `create unique index if not exists ${sqlIdent(`${name}_open_record_idx`)} on ${e} (${ce("subjectType")}, ${ce("subjectId")}, ${ce("requestedBy")}) where ${ce("status")} in ('pending', 'running') and ${ce("subject")} = 'record';
`
    : "";

  return `${columns}${formatColumn}alter table ${e} drop constraint if exists ${check};
alter table ${e} add constraint ${check} check (case ${ce("subject")}
  when 'user' then ${ce("user")} is not null and ${ce("tenant")} is null${unset}
  when 'organization' then ${ce("tenant")} is not null and ${ce("user")} is null${unset}${record}
  else false
end);
${formatCheck}${index}`;
}

interface SubjectExportParts {
  readonly exportJson: (row: string) => string;
  readonly requestedEvent: string;
  readonly can: (tenant: string) => string;
}

/**
 * The record's own row, then its table's `<table>_reveal` over it as the
 * caller, so encrypted columns come back decrypted and `auditReads` logs the
 * read.
 */
function recordBranch(ctx: BlockSqlContext, type: string): string {
  const subject = ctx.subjects[type]!;
  const [schema, table] = splitTable(subject.table);

  const tenant =
    subject.tenant === false
      ? "null"
      : `s.${sqlIdent(subject.tenant ?? ctx.naming.rename("organization_id"))}`;

  const match = subjectIdMatches(
    {
      table: subject.table,
      ...(subject.id === undefined ? {} : { id: subject.id }),
      ...(subject.idType === undefined ? {} : { idType: subject.idType }),
      extra: {},
    },
    "request_subject_export.subject_id",
  );

  return `when ${sqlString(type)} then
      select to_jsonb(s.*), ${tenant} into v_record, v_tenant
      from ${quotedTable(subject.table)} s where ${match};
      v_name := ${sqlString(`${schema}.${table}`)};
      v_reveal := ${sqlString(`${table}_reveal`)};
      v_reveal_schema := ${sqlString(schema)};`;
}

function conversationReads(
  ctx: BlockSqlContext,
  types: readonly string[],
): ReadonlyMap<string, string> {
  if (!ctx.installed("messaging")) {
    return new Map();
  }

  const messaging = ctx.of("messaging");
  const can = messaging.fn("can_conversation");
  const id = "(request_subject_export.subject_id)::uuid";

  const conversations = messaging.table("conversations");
  const messages = messaging.table("messages");

  const check = (type: string): string | undefined => {
    const table = ctx.subjects[type]?.table;

    if (table === undefined) {
      return undefined;
    }

    if (quotedTable(table) === conversations) {
      return `coalesce(${can}(${id}, 'read'), false)`;
    }

    if (quotedTable(table) === messages) {
      return `exists (select 1 from ${messages} m where m.${messaging.col("messages", "id")} = ${id} and coalesce(${can}(m.${messaging.col("messages", "conversation")}, 'read'), false))`;
    }

    return undefined;
  };

  return new Map(
    types.flatMap((type): (readonly [string, string])[] => {
      const sql = check(type);

      return sql === undefined ? [] : [[type, sql]];
    }),
  );
}

/** The values table of every custom-fields instance, when the export reads it. */
function customFieldValues(
  ctx: BlockSqlContext,
): readonly {
  readonly fields: BlockSqlContext;
  readonly table: ManifestTable;
}[] {
  if (!ctx.installedModules.includes("custom-fields")) {
    return [];
  }

  return ctx
    .everyInstance()
    .filter((of) => of.module === "custom-fields")
    .flatMap((fields) => {
      const { schema, name } = fields.tableName("values");

      const table = manifestTables(fields).find(
        (each) => each.name === `${schema}.${name}`,
      );

      return table?.record === undefined ? [] : [{ fields, table }];
    });
}

/**
 * The SQL that adds the custom field values of one instance to `v_parts`. They
 * decrypt through get_field_values as the caller, which also leaves out the
 * fields the caller may not read.
 */
function customFieldsSql(
  fields: BlockSqlContext,
  table: ManifestTable,
): string {
  const { record } = table;
  const omit = table.omit ?? [];
  const text = fields.col("values", "valueText").replaceAll('"', "");
  const id = fields.col("values", "id");

  const tenant =
    record?.tenant === undefined
      ? ""
      : ` and t.${sqlIdent(record.tenant)}::text = v_tenant::text`;

  const without =
    omit.length === 0
      ? ""
      : ` - array[${omit.map((column) => sqlString(column)).join(", ")}]::text[]`;

  return `if v_tenant is not null then
    v_fields := coalesce(${fields.fn("get_field_values")}(v_tenant, request_subject_export.subject_type, request_subject_export.subject_id), '[]'::jsonb);
    select coalesce(jsonb_agg(((to_jsonb(t.*)${without}) || jsonb_build_object(${sqlString(text)}, f.value ->> 'text')) order by t.ctid), '[]'::jsonb) into v_rows
    from ${table.table} t
    join jsonb_array_elements(v_fields) f on f.value ->> 'id' = t.${id}::text
    where t.${sqlIdent(record?.type ?? "")}::text = request_subject_export.subject_type and t.${sqlIdent(record?.id ?? "")}::text = request_subject_export.subject_id${tenant};
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(${sqlString(table.name)}, v_rows);
    end if;
  end if;`;
}

/**
 * The SQL that adds each block's rows about the record to `v_parts`. Every
 * block names its tables and subject columns in its own manifest, so this loop
 * stays the same when a block is added.
 */
function entriesSql(ctx: BlockSqlContext): string {
  const custom = customFieldValues(ctx);

  const loop = `for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from ${BLOCK_MANIFESTS} s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null${custom
      .map(
        ({ table }) => `
      and t.value ->> 'name' <> ${sqlString(table.name)}`,
      )
      .join("")}
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;`;

  return [
    loop,
    ...custom.map(({ fields, table }) => customFieldsSql(fields, table)),
  ].join("\n  ");
}

/**
 * The private table that holds a record export's rows until the export job
 * writes them, and `request_subject_export`. Empty when the exports table lacks
 * the subject columns.
 */
export function subjectExportSql(
  ctx: BlockSqlContext,
  parts: SubjectExportParts,
): string {
  if (!subjectExportsOn(ctx)) {
    return `
create or replace function ${ctx.fn("request_subject_export")}(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  ${fail("DATA_EXPORT_SUBJECT", "The exports table has no subject_type and subject_id columns", "0A000")}
end;
$$;
revoke execute on function ${ctx.fn("request_subject_export")}(text, text, text) from public, anon;
grant execute on function ${ctx.fn("request_subject_export")}(text, text, text) to authenticated, service_role;
`;
  }

  const id = ctx.idType;
  const e = ctx.table("exports");
  const c = ctx.table("contents");
  const ce = (logical: string): string => ctx.col("exports", logical);
  const cc = (logical: string): string => ctx.col("contents", logical);
  const fn = ctx.fn("request_subject_export");
  const formatted = ctx.has("exports", "format");

  const types = Object.keys(ctx.subjects);

  const lookup =
    types.length === 0
      ? fail("DATA_EXPORT_SUBJECT", "No record type can be exported", "22023")
      : `case request_subject_export.subject_type
    ${types.map((type) => recordBranch(ctx, type)).join("\n    ")}
    else
      ${fail("DATA_EXPORT_SUBJECT", "subject_type is not a record type in config.recordTypes", "22023")}
  end case;`;

  const declares = (type: string, action: string): boolean =>
    ctx.installed("subjects") &&
    Object.hasOwn(ctx.subjects[type]?.permissions ?? {}, action);

  const canSubject = (action: string): string =>
    `coalesce(${ctx.of("subjects").fn("can_subject")}(request_subject_export.subject_type, request_subject_export.subject_id, ${sqlString(action)}), false)`;

  const managed = types.filter((type) => declares(type, "manage"));

  const manage =
    managed.length === 0
      ? ""
      : ` or (request_subject_export.subject_type in (${managed.map((type) => sqlString(type)).join(", ")}) and ${canSubject("manage")})`;

  const owned = types.filter((type) => declares(type, "export"));
  const conversations = conversationReads(ctx, types);

  const readable = [
    ...types
      .filter(
        (type) =>
          !owned.includes(type) &&
          !conversations.has(type) &&
          declares(type, "read"),
      )
      .map((type) => [type, canSubject("read")] as const),
    ...conversations,
  ];

  const tenantGate = `(v_tenant is not null and ${parts.can("v_tenant")})${manage}`;

  const readGate =
    readable.length === 0
      ? tenantGate
      : `(${tenantGate}) and (case request_subject_export.subject_type
      ${readable.map(([type, check]) => `when ${sqlString(type)} then ${check}`).join("\n      ")}
      else true
    end)`;

  const gate =
    owned.length === 0
      ? readGate
      : `case
      when request_subject_export.subject_type in (${owned.map((type) => sqlString(type)).join(", ")}) then ${canSubject("export")}
      else ${readGate}
    end`;

  const custom = omitPatternOf(ctx);

  const secrets = sqlString(
    custom === undefined || custom === SECRET_COLUMNS
      ? SECRET_COLUMNS
      : `${SECRET_COLUMNS}|${custom}`,
  );

  const fields = customFieldValues(ctx).length > 0;

  return `
-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
create table if not exists ${c} (
  ${cc("export")} uuid primary key references ${e} (${ce("id")}) on delete cascade,
  ${cc("parts")} jsonb not null default '{}'::jsonb
);
${lockTable(c)}

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function ${fn}(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${e};
  v_tenant ${id};
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;${fields ? "\n  v_fields jsonb;" : ""}
  v_parts jsonb := '{}'::jsonb;
begin
  if auth.uid() is null then
    ${fail("DATA_EXPORT_FORBIDDEN", "Sign in to export data")}
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    ${fail("DATA_EXPORT_FORMAT", "format must be ndjson or csv", "22023")}
  end if;
  ${lookup}
  if v_record is null or not (${gate}) then
    ${fail("DATA_EXPORT_FORBIDDEN", "You may not export this record")}
  end if;
  select * into v_row from ${e} x
  where x.${ce("subject")} = 'record' and x.${ce("subjectType")} = request_subject_export.subject_type
    and x.${ce("subjectId")} = request_subject_export.subject_id and x.${ce("requestedBy")} = auth.uid()
    and x.${ce("status")} in ('pending', 'running');
  if v_row.${ce("id")} is not null then
    return ${parts.exportJson("v_row")};
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from ${ctx.fn("data_lifecycle_tables")}() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from ${BLOCK_MANIFESTS} s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* ${secrets});
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  ${entriesSql(ctx)}
  insert into ${e} (${ce("subject")}, ${ce("tenant")}, ${ce("subjectType")}, ${ce("subjectId")}${formatted ? `, ${ce("format")}` : ""})
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id${formatted ? ", request_subject_export.format" : ""})
  returning * into v_row;
  insert into ${c} (${cc("export")}, ${cc("parts")}) values (v_row.${ce("id")}, v_parts);
  ${parts.requestedEvent}
  return ${parts.exportJson("v_row")};
end;
$$;
revoke execute on function ${fn}(text, text, text) from public, anon;
grant execute on function ${fn}(text, text, text) to authenticated, service_role;
`;
}

/** The file names of a record export, for `claim_data_export`. */
export function subjectExportTables(ctx: BlockSqlContext, row: string): string {
  const c = ctx.table("contents");
  const cc = (logical: string): string => ctx.col("contents", logical);

  return `(select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from ${c} c, jsonb_object_keys(c.${cc("parts")}) k(key)
      where c.${cc("export")} = ${row}.${ctx.col("exports", "id")})`;
}

/**
 * The page of a record export's rows `data_export_rows` returns: `after` is the
 * offset into the stored rows.
 */
export function subjectExportRows(ctx: BlockSqlContext): string {
  if (!subjectExportsOn(ctx)) {
    return "";
  }

  const c = ctx.table("contents");
  const cc = (logical: string): string => ctx.col("contents", logical);
  const size = "greatest(1, least(data_export_rows.page_size, 10000))";

  return `if v_row.${ctx.col("exports", "subject")}::text = 'record' then
    select c.${cc("parts")} -> data_export_rows.table_name into v_rows
    from ${c} c where c.${cc("export")} = v_row.${ctx.col("exports", "id")};
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      ${raise("The export has no table %", "22023", "DATA_EXPORT_TABLE", "data_export_rows.table_name")}
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + ${size}),
      'after', case when v_offset + ${size} < jsonb_array_length(v_rows) then (v_offset + ${size})::text end
    );
  end if;
  `;
}
