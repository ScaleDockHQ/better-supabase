import type { VersionsEvents } from "../../blocks/versions/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { Subject } from "../subjects.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import {
  extraFieldsArg,
  fail,
  lockTable,
  pageSize,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  sha256HexSql,
  userGrant,
  withExtraFields,
  writeExtraColumns,
} from "../shared.ts";
import { subjectWritable } from "../subject-write.ts";
import {
  qualifiedTable,
  subjectIdMatches,
  subjectReadable,
  subjectsOption,
} from "../subjects.ts";
import { aiDocumentSubject } from "./ai-files-names.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { canonicalJsonSql } from "./versions-canonical-json.ts";

const SUBJECT_PAYLOAD = ["organizationId", "subjectType", "subjectId"] as const;

const EVENTS: BlockSqlEvents<VersionsEvents> = {
  "version.created": {
    subject: "versions",
    payload: [...SUBJECT_PAYLOAD, "id", "number", "label", "source"],
  },
  "version.restored": {
    subject: "versions",
    payload: [...SUBJECT_PAYLOAD, "id", "number", "restoredFrom"],
  },
  "version.deleted": {
    subject: "versions",
    payload: [...SUBJECT_PAYLOAD, "id", "number"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    version: { table: "versions", singular: "version", primary: true },
  },
  events: EVENTS,
  hooks: [
    "before_version_snapshot",
    "after_version_snapshot",
    "before_version_restore",
    "after_version_restore",
  ],
  options: ["keep", "debounce"],
  tables: {
    versions: {
      name: "versions",
      app: {},
      lifecycle: {
        tenant: "tenant",
        user: "createdBy",
        export: true,
        // An erasure blanks what the version kept and leaves its hash, so the
        // history still proves which content existed and when.
        erase: { mode: "anonymize", personal: ["content", "storagePath"] },
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        number: "number",
        label: "label",
        content: "content",
        storagePath: "storage_path",
        contentHash: "content_hash",
        fileHash: "file_hash",
        hashVersion: "hash_version",
        source: "source",
        frozen: "frozen",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
  },
};

const COLUMN = /^[a-z_][a-z0-9_]*$/;
const FUNCTION = /^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)?$/;
const RESTORING = "better_supabase.restoring_version";

interface Versioned {
  readonly type: string;
  readonly subject: Subject;
  /** The columns a snapshot copies and a restore writes back. */
  readonly columns: readonly string[];
  /** `schema.function(subject_id text, content jsonb)` that applies a restore. */
  readonly apply?: string;
  /** Snapshot on every change to `columns`, debounced. */
  readonly auto: boolean;
  /** Freeze a version when `column` changes to one of `values`. */
  readonly freeze?: { readonly column: string; readonly values: string[] };
}

function versioned(ctx: BlockSqlContext): readonly Versioned[] {
  const where = "blocks.versions.on";

  return subjectsOption(
    ctx,
    ["columns", "apply", "auto", "freeze", "versions"],
    { always: (entry) => entry.versions !== undefined },
  ).map(([type, subject]) => {
    const extra = subject.extra;
    const table = isRecord(extra["versions"]) ? extra["versions"] : {};
    const columns = extra["columns"] ?? table["columns"] ?? [];

    if (!isColumnList(columns)) {
      throw new TypeError(
        `${where}.${type}.columns must be a list of column names`,
      );
    }

    const apply = extra["apply"];

    if (
      apply !== undefined &&
      (typeof apply !== "string" || !FUNCTION.test(apply))
    ) {
      throw new TypeError(
        `${where}.${type}.apply must name a function, such as public.apply_document_version`,
      );
    }

    const auto = extra["auto"] ?? table["auto"] ?? false;

    if (typeof auto !== "boolean") {
      throw new TypeError(`${where}.${type}.auto must be true or false`);
    }

    const freeze = freezeOf(extra["freeze"], `${where}.${type}.freeze`);

    if ((auto || freeze) && columns.length === 0) {
      throw new TypeError(
        `${where}.${type}: auto and freeze snapshot the columns listed in columns`,
      );
    }

    return {
      type,
      subject,
      columns,
      ...(apply === undefined ? {} : { apply }),
      auto,
      ...(freeze === undefined ? {} : { freeze }),
    };
  });
}

const isColumnList = (value: unknown): value is string[] =>
  Array.isArray(value) &&
  value.every((column) => typeof column === "string" && COLUMN.test(column));

const isFreezeValues = (value: unknown): value is string[] =>
  Array.isArray(value) &&
  value.length > 0 &&
  value.every(
    (item) =>
      typeof item === "string" && item.length > 0 && !item.includes(","),
  );

interface FreezeInput {
  readonly column?: unknown;
  readonly values?: unknown;
}

const isFreezeInput = (value: unknown): value is FreezeInput =>
  typeof value === "object" && value !== null && !Array.isArray(value);

function freezeOf(
  value: unknown,
  where: string,
): Versioned["freeze"] | undefined {
  if (value === undefined) {
    return undefined;
  }

  const expected = `${where} must be { column, values }`;

  if (!isFreezeInput(value)) {
    throw new TypeError(expected);
  }

  const { column, values } = value;

  if (typeof column !== "string" || !COLUMN.test(column)) {
    throw new TypeError(expected);
  }

  if (!isFreezeValues(values)) {
    throw new TypeError(
      `${where}.values must be a list of values without commas`,
    );
  }

  return { column, values };
}

const functionName = (name: string): string =>
  name.includes(".")
    ? name
        .split(".")
        .map((part) => sqlIdent(part))
        .join(".")
    : `public.${sqlIdent(name)}`;

/** `jsonb_object_agg` of `columns` from the row `s` of `subject`, into `target`. */
function captureCase(
  list: readonly Versioned[],
  type: string,
  id: string,
  target: string,
): string {
  const whens = list
    .filter((entry) => entry.columns.length > 0)
    .map(
      (entry) => `    when ${sqlString(entry.type)} then
      select jsonb_object_agg(e.key, e.value) into ${target}
      from ${qualifiedTable(entry.subject.table)} s, jsonb_each(to_jsonb(s)) e
      where ${subjectIdMatches(entry.subject, id)}
        and e.key = any (${sqlString(`{${entry.columns.join(",")}}`)}::text[]);`,
    );

  if (whens.length === 0) {
    return "";
  }

  return `case ${type}
${whens.join("\n")}
    else null;
  end case;`;
}

function restoreCase(list: readonly Versioned[]): string {
  const whens = list.flatMap((entry) => {
    if (entry.apply !== undefined) {
      return [
        `    when ${sqlString(entry.type)} then
      perform ${functionName(entry.apply)}(v_subject_id, v_content);`,
      ];
    }

    if (entry.columns.length === 0) {
      return [];
    }

    const table = qualifiedTable(entry.subject.table);

    const sets = entry.columns
      .map((column) => `${sqlIdent(column)} = r.${sqlIdent(column)}`)
      .join(", ");

    return [
      `    when ${sqlString(entry.type)} then
      update ${table} s set ${sets}
      from jsonb_populate_record(null::${table}, v_content) r
      where ${subjectIdMatches(entry.subject, "v_subject_id")};`,
    ];
  });

  const unsupported = fail(
    "VERSION_RESTORE_UNSUPPORTED",
    "this subject type has no columns or apply function to restore into",
    "22023",
  );

  if (whens.length === 0) {
    return unsupported;
  }

  return `perform set_config(${sqlString(RESTORING)}, 'on', true);
  case v_subject_type
${whens.join("\n")}
    else
      ${unsupported}
  end case;
  perform set_config(${sqlString(RESTORING)}, '', true);`;
}

function captureTriggers(
  ctx: BlockSqlContext,
  list: readonly Versioned[],
): string {
  const capture = ctx.fn("versions_capture");

  return list
    .flatMap((entry) => {
      const table = qualifiedTable(entry.subject.table);

      const args = (freeze: Versioned["freeze"]) =>
        [
          entry.type,
          entry.subject.id ?? "id",
          entry.subject.tenant === false
            ? ""
            : (entry.subject.tenant ?? "organization_id"),
          entry.columns.join(","),
          freeze?.column ?? "",
          freeze?.values.join(",") ?? "",
        ]
          .map((value) => sqlString(value))
          .join(", ");

      const statements: string[] = [];

      if (entry.auto) {
        const trigger = ctx.trigger(`versions_${entry.type}_auto`);
        statements.push(`drop trigger if exists ${trigger} on ${table};
create trigger ${trigger}
  after insert or update of ${entry.columns.map((column) => sqlIdent(column)).join(", ")} on ${table}
  for each row execute function ${capture}(${args(undefined)});`);
      }

      if (entry.freeze) {
        const trigger = ctx.trigger(`versions_${entry.type}_freeze`);
        statements.push(`drop trigger if exists ${trigger} on ${table};
create trigger ${trigger}
  after insert or update of ${sqlIdent(entry.freeze.column)} on ${table}
  for each row execute function ${capture}(${args(entry.freeze)});`);
      }

      return statements;
    })
    .join("\n\n");
}

/**
 * The versions table and its tenant index. ai-files' upgrade creates it too, so
 * its document versions can move before the module files run.
 */
function versionsTableDdl(ctx: BlockSqlContext): string {
  const versions = ctx.table("versions");
  const c = (column: string): string => ctx.col("versions", column);

  return `create table if not exists ${versions} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("subjectType")} text not null,
  ${c("subjectId")} text not null,
  ${c("number")} integer not null check (${c("number")} > 0),
  ${c("label")} text check (length(${c("label")}) between 1 and 120),
  ${c("content")} jsonb,
  ${c("storagePath")} text,
  ${c("contentHash")} text not null,
  ${c("fileHash")} text check (${c("fileHash")} ~ '^[0-9a-f]{64}$'),
  ${c("hashVersion")} smallint not null default 1 check (${c("hashVersion")} in (1, 2, 3)),
  ${c("source")} text not null default 'manual' check (${c("source")} in ('manual', 'auto', 'restore')),
  ${c("frozen")} boolean not null default false,
  ${c("createdBy")} uuid,
  ${c("createdAt")} timestamptz not null default now(),
  unique (${c("subjectType")}, ${c("subjectId")}, ${c("number")})
);
-- A hash_version 1 version hashes its content's jsonb text and storage path;
-- version 2 its content's jsonb text and the SHA-256 of the file's bytes
-- (file_hash); version 3 the RFC 8785 canonical JSON of its content and the
-- file's SHA-256, else the storage path. An erased version keeps its hash and
-- loses its content and path.
alter table ${versions} add column if not exists ${c("fileHash")} text check (${c("fileHash")} ~ '^[0-9a-f]{64}$');
alter table ${versions} add column if not exists ${c("hashVersion")} smallint not null default 1 check (${c("hashVersion")} in (1, 2, 3));
create index if not exists ${sqlIdent(`${ctx.tableName("versions").name}_tenant_idx`)} on ${versions} (${c("tenant")});`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const versions = ctx.table("versions");
  const c = (column: string): string => ctx.col("versions", column);
  const read = ctx.permission("read", OPERATIONS["versions.read"]);
  const create = ctx.permission("create", OPERATIONS["versions.create"]);
  const restore = ctx.permission("restore", OPERATIONS["versions.restore"]);
  const manage = ctx.permission("manage", OPERATIONS["versions.manage"]);
  const list = versioned(ctx);

  const current = captureCase(
    list,
    "v_subject_type",
    "v_subject_id",
    "v_current",
  );

  const subjects = list.map((entry) => [entry.type, entry.subject] as const);
  const keep = ctx.number("keep", 50);
  const debounce = ctx.number("debounce", 300);

  if (!Number.isInteger(keep) || keep < 1) {
    throw new TypeError("blocks.versions.options.keep must be at least 1");
  }

  if (!Number.isInteger(debounce) || debounce < 0) {
    throw new TypeError(
      "blocks.versions.options.debounce must be a whole number of seconds",
    );
  }

  const fn = (name: string): string => ctx.fn(name);

  const readable = (prefix: string) =>
    subjectReadable(ctx, subjects, {
      type: `${prefix}subject_type`,
      id: `${prefix}subject_id`,
      tenant: `${prefix}tenant`,
    });

  const forbidden = fail(
    "VERSION_FORBIDDEN",
    "not allowed to read these versions",
  );

  const notFound = fail("VERSION_NOT_FOUND", "version not found", "P0002");
  // The version's extra columns: snapshot_version sets them, reads by
  // members return them under fields; the anon read of a shared version
  // leaves them out.
  const extras = ctx.extraColumns("versions", ["fields", "content"]);
  const extra = extraFieldsArg(extras);

  const summary = (row: string, withFields = true): string =>
    withExtraFields(
      `jsonb_build_object('id', ${row}.${c("id")}, 'number', ${row}.${c("number")}, 'label', ${row}.${c("label")}, 'source', ${row}.${c("source")}, 'frozen', ${row}.${c("frozen")}, 'contentHash', ${row}.${c("contentHash")}, 'storagePath', ${row}.${c("storagePath")}, 'fileSha256', ${row}.${c("fileHash")}, 'hashVersion', ${row}.${c("hashVersion")}, 'subjectType', ${row}.${c("subjectType")}, 'subjectId', ${row}.${c("subjectId")}, 'createdBy', ${row}.${c("createdBy")}, 'createdAt', ${row}.${c("createdAt")})`,
      row,
      withFields ? extras : [],
    );

  // ai-files keeps the versions of its documents here; only its functions,
  // which check the document, read or write them.
  const own = (type: string): string =>
    ctx.installed("ai-files")
      ? ` and ${type} <> ${sqlString(aiDocumentSubject(ctx.of("ai-files")))}`
      : "";

  // A version answers as missing to a caller who can't read it, as the read
  // policies decide: versions.read in its organization, and never an AI
  // document's version.
  const hidden = (tenant: string, type: string): string =>
    `if not (${SERVICE_CALLER} or (${ctx.can("tenant", tenant, read)}${own(type)})) then
    ${notFound}
  end if;`;

  const versionIdKey = {
    expr: `x.${c("id")}`,
    dir: "asc",
    type: "uuid",
  } as const;

  const newestKeys = [
    { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
    versionIdKey,
  ] as const;

  const versionPage = {
    name: "page_versions",
    from: versions,
    alias: "x",
    where: [
      `x.${c("tenant")} = page_versions.tenant`,
      filterAny("subjectType", `x.${c("subjectType")}`),
      filterAny("subjectId", `x.${c("subjectId")}`),
      filterAny("source", `x.${c("source")}`),
      `(v_search is null or x.${c("label")} ilike v_search or x.${c("subjectId")} ilike v_search)`,
      `(${SERVICE_CALLER} or (${subjectReadable(ctx, subjects, { type: `x.${c("subjectType")}`, id: `x.${c("subjectId")}`, tenant: `x.${c("tenant")}` })}${own(`x.${c("subjectType")}`)}))`,
    ],
    keys: newestKeys,
    sorts: {
      createdAt: newestKeys,
      number: [
        { expr: `x.${c("number")}`, dir: "desc", type: "integer" },
        ...newestKeys,
      ],
    },
    facets: {
      source: `x.${c("source")}`,
      subjectType: `x.${c("subjectType")}`,
    },
    rowJson: summary("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("VERSION_INVALID", message, "22023"),
  } as const;

  const privateDocuments = ctx.installed("ai-files")
    ? `\n${renderPolicy(makePolicy({ table: versions, name: ctx.of("ai-files").naming.rename("versions_ai_documents"), command: "select", roles: ["authenticated"], permissive: false, using: `${c("subjectType")} <> ${sqlString(aiDocumentSubject(ctx.of("ai-files")))}` }), { target: versions })}`
    : "";

  const tables = ctx.manages
    ? `${versionsTableDdl(ctx)}
${lockTable(versions, { read: true })}
${renderPolicy(makePolicy({ table: versions, name: ctx.naming.rename("versions_read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(c("tenant"), read) }), { target: versions })}${privateDocuments}
`
    : "";

  const capture = captureCase(
    list,
    "snapshot_version.subject_type",
    "snapshot_version.subject_id",
    "v_content",
  );

  return `${schemaPreamble(ctx)}
${tables}
${canonicalJsonSql(ctx)}

-- Writes a version, numbered per subject. A version without a label whose
-- content matches the latest is not written again; an auto snapshot within
-- the debounce window of the previous auto snapshot replaces its content.
-- Keeps the newest ${String(keep)} versions without a label or freeze.
drop function if exists ${fn("version_insert")}(${ctx.idType}, text, text, jsonb, text, text, text, boolean, uuid);
create or replace function ${fn("version_insert")}(tenant ${ctx.idType}, subject_type text, subject_id text, content jsonb, storage_path text, label text, source text, frozen boolean, actor uuid, file_sha256 text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text := ${sha256HexSql(`coalesce(${fn("canonical_json")}(nullif(version_insert.content, 'null'::jsonb)), '') || coalesce(version_insert.file_sha256, version_insert.storage_path, '')`)};
  v_hash_version smallint := 3;
  v_last_id uuid;
  v_last_number integer;
  v_last_hash text;
  v_last_open boolean;
  v_last_source text;
  v_last_at timestamptz;
  v_id uuid;
  v_number integer;
begin
  if version_insert.content is null and version_insert.storage_path is null then
    ${fail("VERSION_CONTENT_REQUIRED", "a version keeps content or a storage path", "22023")}
  end if;
  perform pg_advisory_xact_lock(hashtextextended('better_supabase.version:' || version_insert.subject_type || ':' || version_insert.subject_id, 0));
  select v.${c("id")}, v.${c("number")}, v.${c("contentHash")}, v.${c("label")} is null and not v.${c("frozen")}, v.${c("source")}, v.${c("createdAt")}
    into v_last_id, v_last_number, v_last_hash, v_last_open, v_last_source, v_last_at
    from ${versions} v
    where v.${c("subjectType")} = version_insert.subject_type and v.${c("subjectId")} = version_insert.subject_id
    order by v.${c("number")} desc
    limit 1;
  if v_last_id is not null and version_insert.label is null and not version_insert.frozen and v_last_hash = v_hash then
    return jsonb_build_object('id', v_last_id, 'number', v_last_number, 'contentHash', v_hash, 'unchanged', true);
  end if;
  if version_insert.source = 'auto' and version_insert.label is null and not version_insert.frozen
    and v_last_open and v_last_source = 'auto' and v_last_at > now() - make_interval(secs => ${String(debounce)}) then
    update ${versions}
      set ${c("content")} = version_insert.content, ${c("storagePath")} = version_insert.storage_path, ${c("contentHash")} = v_hash, ${c("fileHash")} = version_insert.file_sha256, ${c("hashVersion")} = v_hash_version
      where ${c("id")} = v_last_id;
    return jsonb_build_object('id', v_last_id, 'number', v_last_number, 'contentHash', v_hash, 'unchanged', false);
  end if;
  v_number := coalesce(v_last_number, 0) + 1;
  insert into ${versions} (${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("number")}, ${c("label")}, ${c("content")}, ${c("storagePath")}, ${c("contentHash")}, ${c("fileHash")}, ${c("hashVersion")}, ${c("source")}, ${c("frozen")}, ${c("createdBy")}, ${c("createdAt")})
  values (version_insert.tenant, version_insert.subject_type, version_insert.subject_id, v_number, version_insert.label, version_insert.content, version_insert.storage_path, v_hash, version_insert.file_sha256, v_hash_version, version_insert.source, version_insert.frozen, version_insert.actor, now())
  returning ${c("id")} into v_id;
  delete from ${versions} v
  where v.${c("subjectType")} = version_insert.subject_type and v.${c("subjectId")} = version_insert.subject_id
    and v.${c("label")} is null and not v.${c("frozen")}
    and v.${c("id")} not in (
      select x.${c("id")} from ${versions} x
      where x.${c("subjectType")} = version_insert.subject_type and x.${c("subjectId")} = version_insert.subject_id
        and x.${c("label")} is null and not x.${c("frozen")}
      order by x.${c("number")} desc
      limit ${String(keep)}
    );
  ${ctx.record({
    type: "version.created",
    payload: `jsonb_build_object('organizationId', version_insert.tenant, 'subjectType', version_insert.subject_type, 'subjectId', version_insert.subject_id, 'id', v_id, 'number', v_number, 'label', version_insert.label, 'source', version_insert.source)`,
    subject: `'versions/' || v_id::text`,
    tenant: "version_insert.tenant",
    audit: false,
  })}
  return jsonb_build_object('id', v_id, 'number', v_number, 'contentHash', v_hash, 'unchanged', false);
end;
$$;
${serviceGrant(`${fn("version_insert")}(${ctx.idType}, text, text, jsonb, text, text, text, boolean, uuid, text)`)}

-- fields: the extra columns (columns your schema files add) to set
-- on the version written, or on the latest one when the content is unchanged.
drop function if exists ${fn("snapshot_version")}(${ctx.idType}, text, text, jsonb, text, text);
drop function if exists ${fn("snapshot_version")}(${ctx.idType}, text, text, jsonb, text, text, jsonb);
${extra.drop(fn("snapshot_version"), `${ctx.idType}, text, text, jsonb, text, text, text`)}
create or replace function ${fn("snapshot_version")}(tenant ${ctx.idType}, subject_type text, subject_id text, content jsonb default null, label text default null, storage_path text default null, file_sha256 text default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_content jsonb := snapshot_version.content;
  v_result jsonb;
begin
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", "snapshot_version.tenant", create)} and ${readable("snapshot_version.")}${own("snapshot_version.subject_type")})) then
    ${fail("VERSION_FORBIDDEN", "not allowed to snapshot this record")}
  end if;
  if snapshot_version.file_sha256 is not null and not ${SERVICE_CALLER} then
    ${fail("VERSION_HASH_FORBIDDEN", "only the service role records a file hash", "42501")}
  end if;
  if v_content is null and snapshot_version.storage_path is null then
    ${capture}
    if v_content is null then
      ${fail("VERSION_CONTENT_REQUIRED", "pass content or a storage path, or list the subject's columns", "22023")}
    end if;
  end if;
  ${ctx.hook("before_version_snapshot", [
    [ctx.idType, "snapshot_version.tenant"],
    ["text", "snapshot_version.subject_type"],
    ["text", "snapshot_version.subject_id"],
  ])}
  v_result := ${fn("version_insert")}(snapshot_version.tenant, snapshot_version.subject_type, snapshot_version.subject_id, v_content, snapshot_version.storage_path, nullif(trim(snapshot_version.label), ''), 'manual', false, auth.uid(), snapshot_version.file_sha256);${writeExtraColumns(versions, extras, "snapshot_version.fields", `x.${c("id")} = (v_result ->> 'id')::uuid`)}
  ${ctx.hook("after_version_snapshot", [
    ["uuid", "(v_result ->> 'id')::uuid"],
    ["text", "snapshot_version.subject_type"],
    ["text", "snapshot_version.subject_id"],
  ])}
  return v_result;
end;
$$;
${userGrant(`${fn("snapshot_version")}(${ctx.idType}, text, text, jsonb, text, text, text${extra.type})`)}

create or replace function ${fn("list_versions")}(tenant ${ctx.idType}, subject_type text, subject_id text, page_size integer default 50, before integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", "list_versions.tenant", read)} and ${readable("list_versions.")}${own("list_versions.subject_type")})) then
    ${forbidden}
  end if;
  select coalesce(jsonb_agg(${summary("v")} order by v.${c("number")} desc), '[]'::jsonb) into v_rows
  from (
    select * from ${versions} x
    where x.${c("tenant")} = list_versions.tenant
      and x.${c("subjectType")} = list_versions.subject_type
      and x.${c("subjectId")} = list_versions.subject_id
      and (list_versions.before is null or x.${c("number")} < list_versions.before)
    order by x.${c("number")} desc
    limit ${pageSize("list_versions.page_size", 50, 200)}
  ) v;
  return v_rows;
end;
$$;
${userGrant(`${fn("list_versions")}(${ctx.idType}, text, text, integer, integer)`)}

-- A keyset page of versions without content, newest first (ADR 1077). filters
-- is { subjectType, subjectId, source (each a value or a list), search, sort
-- (createdAt, number), direction, facet, count, limit, after, paged,
-- total, totalCap }. The caller sees the versions of the records they can read.
create or replace function ${fn("page_versions")}(tenant ${ctx.idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_versions.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(versionPage)}
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "page_versions.tenant", read)}) then
    ${forbidden}
  end if;
  ${listBody(versionPage)}
end;
$$;
${userGrant(`${fn("page_versions")}(${ctx.idType}, jsonb)`)}

create or replace function ${fn("get_version")}(version_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${versions}%rowtype;
begin
  ${loadRecord(`select * into v_row from ${versions} where ${c("id")} = get_version.version_id;`, notFound, hidden(`v_row.${c("tenant")}`, `v_row.${c("subjectType")}`))}
  if not (${SERVICE_CALLER} or ${subjectReadable(ctx, subjects, { type: `v_row.${c("subjectType")}`, id: `v_row.${c("subjectId")}`, tenant: `v_row.${c("tenant")}` })}) then
    ${forbidden}
  end if;
  return ${summary("v_row")} || jsonb_build_object('content', v_row.${c("content")});
end;
$$;
${userGrant(`${fn("get_version")}(uuid)`)}

-- Many versions with their content in one read, in the order requested. The
-- read check runs once per distinct record; a version that is missing or that
-- the caller cannot read is left out instead of failing the batch.
create or replace function ${fn("get_versions")}(version_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return (
  with wanted as (
    select x.* from ${versions} x where x.${c("id")} = any (get_versions.version_ids)
  ),
  allowed as materialized (
    select q.${c("tenant")}, q.${c("subjectType")}, q.${c("subjectId")}
    from (select distinct w.${c("tenant")}, w.${c("subjectType")}, w.${c("subjectId")} from wanted w) q
    where ${SERVICE_CALLER} or (${ctx.can("tenant", `q.${c("tenant")}`, read)} and ${subjectReadable(ctx, subjects, { type: `q.${c("subjectType")}`, id: `q.${c("subjectId")}`, tenant: `q.${c("tenant")}` })}${own(`q.${c("subjectType")}`)})
  )
  select coalesce(jsonb_agg(${summary("v")} || jsonb_build_object('content', v.${c("content")}) order by array_position(get_versions.version_ids, v.${c("id")})), '[]'::jsonb)
  from wanted v
  join allowed a on a.${c("tenant")} = v.${c("tenant")} and a.${c("subjectType")} = v.${c("subjectType")} and a.${c("subjectId")} = v.${c("subjectId")}
  );
end;
$$;
${userGrant(`${fn("get_versions")}(uuid[])`)}
${
  ctx.installed("share-links")
    ? `
-- A share link pinned to a version (create_share_link's version_id) reads
-- that version with the token alone, for anon. Volatile: resolving the link
-- counts a use.
create or replace function ${fn("get_shared_version")}(token text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_link jsonb;
  v_row ${versions}%rowtype;
begin
  if get_shared_version.token is null or get_shared_version.token !~ '^[0-9a-f]{48}$' then
    return null;
  end if;
  v_link := ${fn("resolve_share_link")}(get_shared_version.token);
  if v_link is null or v_link ->> 'versionId' is null then
    return null;
  end if;
  ${loadRecordUnguarded(
    `select * into v_row from ${versions}
  where ${c("id")} = (v_link ->> 'versionId')::uuid
    and ${c("subjectType")} = v_link ->> 'subjectType'
    and ${c("subjectId")} = v_link ->> 'subjectId';`,
    `return null;`,
    "claimed or matched by secret",
  )}
  return (${summary("v_row", false)} - 'createdBy') || jsonb_build_object('content', v_row.${c("content")});
end;
$$;
revoke all on function ${fn("get_shared_version")}(text) from public, anon, authenticated;
grant execute on function ${fn("get_shared_version")}(text) to anon, authenticated, service_role;
`
    : ""
}

-- Writes a version's content back to its subject, through the subject's apply
-- function or its columns, then records the result as a new version. With
-- fields, only those keys come from the version and the rest keep the row's
-- current values, so the subject needs columns to read them from.
drop function if exists ${fn("restore_version")}(uuid);
create or replace function ${fn("restore_version")}(version_id uuid, fields text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_subject_type text;
  v_subject_id text;
  v_number integer;
  v_content jsonb;
  v_path text;
  v_current jsonb;
  v_result jsonb;
begin
  select ${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("number")}, ${c("content")}, ${c("storagePath")}
    into v_tenant, v_subject_type, v_subject_id, v_number, v_content, v_path
    from ${versions} where ${c("id")} = restore_version.version_id;
  if v_subject_type is null then
    ${notFound}
  end if;
  ${hidden("v_tenant", "v_subject_type")}
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", "v_tenant", restore)} and ${subjectReadable(ctx, subjects, { type: "v_subject_type", id: "v_subject_id", tenant: "v_tenant" })} and ${subjectWritable(ctx, subjects, { type: "v_subject_type", tenant: "v_tenant" })}${own("v_subject_type")})) then
    ${fail("VERSION_FORBIDDEN", "not allowed to restore this version")}
  end if;
  if v_content is null and v_path is null then
    ${fail("VERSION_ERASED", "the version's content was erased; only its hash is kept", "22023")}
  end if;
  if v_content is null then
    ${fail("VERSION_RESTORE_UNSUPPORTED", "a version kept in Storage is restored by the app", "22023")}
  end if;
  if restore_version.fields is not null then
    if cardinality(restore_version.fields) = 0 then
      ${fail("VERSION_FIELDS_EMPTY", "list at least one field to restore, or pass null to restore the whole version", "22023")}
    end if;
    if exists (select 1 from unnest(restore_version.fields) f where not (v_content ? f)) then
      ${fail("VERSION_FIELD_UNKNOWN", "a field to restore is not in this version", "22023")}
    end if;${current ? `\n    ${current}` : ""}
    if v_current is null then
      ${fail("VERSION_RESTORE_UNSUPPORTED", "this subject type has no columns to keep, so it restores whole versions only", "22023")}
    end if;
    v_content := v_current || (
      select jsonb_object_agg(e.key, e.value) from jsonb_each(v_content) e
      where e.key = any (restore_version.fields)
    );
  end if;
  ${ctx.hook("before_version_restore", [["uuid", "restore_version.version_id"]])}
  ${restoreCase(list)}
  v_result := ${fn("version_insert")}(v_tenant, v_subject_type, v_subject_id, v_content, null, null, 'restore', false, auth.uid());
  ${ctx.record({
    type: "version.restored",
    payload: `jsonb_build_object('organizationId', v_tenant, 'subjectType', v_subject_type, 'subjectId', v_subject_id, 'id', (v_result ->> 'id')::uuid, 'number', (v_result ->> 'number')::integer, 'restoredFrom', v_number, 'fields', to_jsonb(restore_version.fields))`,
    subject: `'versions/' || (v_result ->> 'id')`,
    tenant: "v_tenant",
    audit: {
      category: "data",
      targetType: "version",
      recordId: "restore_version.version_id::text",
      summary: `'restored version ' || v_number::text`,
    },
  })}
  ${ctx.hook("after_version_restore", [
    ["uuid", "restore_version.version_id"],
    ["uuid", "(v_result ->> 'id')::uuid"],
  ])}
  return v_result || jsonb_build_object('content', v_content, 'restoredFrom', v_number);
end;
$$;
${userGrant(`${fn("restore_version")}(uuid, text[])`)}

-- A label keeps a version out of retention; null removes it.
create or replace function ${fn("label_version")}(version_id uuid, label text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_subject_type text;
  v_subject_id text;
begin
  select ${c("tenant")}, ${c("subjectType")}, ${c("subjectId")} into v_tenant, v_subject_type, v_subject_id
    from ${versions} where ${c("id")} = label_version.version_id;
  if v_subject_type is null then
    ${notFound}
  end if;
  ${hidden("v_tenant", "v_subject_type")}
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", "v_tenant", create)} and ${subjectReadable(ctx, subjects, { type: "v_subject_type", id: "v_subject_id", tenant: "v_tenant" })}${own("v_subject_type")})) then
    ${fail("VERSION_FORBIDDEN", "not allowed to label this version")}
  end if;
  ${requireTouched(
    `update ${versions} set ${c("label")} = nullif(trim(label_version.label), '')
    where ${c("id")} = label_version.version_id and not ${c("frozen")};`,
    fail("VERSION_FROZEN", "a frozen version keeps its label", "55000"),
  )}
  return true;
end;
$$;
${userGrant(`${fn("label_version")}(uuid, text)`)}

create or replace function ${fn("delete_version")}(version_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType};
  v_subject_type text;
  v_subject_id text;
  v_number integer;
  v_frozen boolean;
begin
  select ${c("tenant")}, ${c("subjectType")}, ${c("subjectId")}, ${c("number")}, ${c("frozen")}
    into v_tenant, v_subject_type, v_subject_id, v_number, v_frozen
    from ${versions} where ${c("id")} = delete_version.version_id;
  if v_subject_type is null then
    ${notFound}
  end if;
  ${hidden("v_tenant", "v_subject_type")}
  if not (${SERVICE_CALLER} or (${ctx.can("tenant", "v_tenant", manage)}${own("v_subject_type")})) then
    ${fail("VERSION_FORBIDDEN", "not allowed to delete versions")}
  end if;
  if v_frozen then
    ${fail("VERSION_FROZEN", "a frozen version can't be deleted", "55000")}
  end if;
  delete from ${versions} where ${c("id")} = delete_version.version_id;
  ${ctx.record({
    type: "version.deleted",
    payload: `jsonb_build_object('organizationId', v_tenant, 'subjectType', v_subject_type, 'subjectId', v_subject_id, 'id', delete_version.version_id, 'number', v_number)`,
    subject: `'versions/' || delete_version.version_id::text`,
    tenant: "v_tenant",
    audit: {
      category: "data",
      targetType: "version",
      recordId: "delete_version.version_id::text",
      summary: `'deleted version ' || v_number::text`,
    },
  })}
  return true;
end;
$$;
${userGrant(`${fn("delete_version")}(uuid)`)}

-- on.<type>.auto and .freeze: tg_argv is the subject type, its
-- id and tenant columns, the snapshot columns, then the freeze column and
-- values (empty for auto). A restore sets ${RESTORING}, so it isn't
-- snapshotted twice.
create or replace function ${fn("versions_capture")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_columns text[] := string_to_array(tg_argv[3], ',');
  v_new jsonb := to_jsonb(new);
  v_old jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) end;
  v_content jsonb;
  v_previous jsonb;
  v_label text;
begin
  if coalesce(current_setting(${sqlString(RESTORING)}, true), '') = 'on' then
    return null;
  end if;
  select jsonb_object_agg(e.key, e.value) into v_content from jsonb_each(v_new) e where e.key = any (v_columns);
  if tg_argv[4] = '' then
    if v_old is not null then
      select jsonb_object_agg(e.key, e.value) into v_previous from jsonb_each(v_old) e where e.key = any (v_columns);
      if v_previous is not distinct from v_content then
        return null;
      end if;
    end if;
    perform ${fn("version_insert")}((v_new ->> tg_argv[2])::${ctx.idType}, tg_argv[0], v_new ->> tg_argv[1], v_content, null, null, 'auto', false, auth.uid());
  else
    v_label := v_new ->> tg_argv[4];
    if v_label = any (string_to_array(tg_argv[5], ',')) and (v_old is null or (v_old ->> tg_argv[4]) is distinct from v_label) then
      perform ${fn("version_insert")}((v_new ->> tg_argv[2])::${ctx.idType}, tg_argv[0], v_new ->> tg_argv[1], v_content, null, v_label, 'auto', true, auth.uid());
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function ${fn("versions_capture")}() from public, anon, authenticated;
${captureTriggers(ctx, list)}
`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("versions", ["fields", "content"]),
  ).contract;

  return [
    {
      name: "version_insert",
      args: [
        "{id}",
        "text",
        "text",
        "jsonb",
        "text",
        "text",
        "text",
        "boolean",
        "uuid",
        "text",
      ],
      returns: "jsonb",
    },
    {
      name: "snapshot_version",
      args: ["{id}", "text", "text", "jsonb", "text", "text", "text", ...extra],
      returns: "jsonb",
    },
    { name: "page_versions", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "get_version", args: ["uuid"], returns: "jsonb" },
    { name: "get_versions", args: ["uuid[]"], returns: "jsonb" },
    { name: "restore_version", args: ["uuid", "text[]"], returns: "jsonb" },
  ];
}

export const VERSIONS: BlockSqlDefinition = {
  name: "versions",
  scopes: ["tenant"],
  title: "Versions",
  description:
    "Numbered snapshots of a subject's content: manual, debounced auto and frozen snapshots, restore through columns or an apply function, and retention.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "audit", "share-links", "ai-files"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 2,
  names: NAMES,
  contract,
  build,
};
