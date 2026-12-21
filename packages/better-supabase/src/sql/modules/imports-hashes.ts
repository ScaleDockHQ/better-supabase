import type { BlockSqlContext } from "../context.ts";

import { serviceGrant } from "../shared.ts";

/**
 * `reapply_import_records` and `export_import_hashes` (ADR 0439), for the
 * service role: the record map's hashes out, and a way to make the next run
 * rewrite what an older version of the mapping code imported.
 */
export function hashFunctions(ctx: BlockSqlContext, runs: string): string {
  const records = ctx.table("records");
  const x = (column: string): string => ctx.col("records", column);
  const r = (column: string): string => ctx.col("runs", column);
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;

  return `
-- Clears the content hash of the records of a source (and entity) that a run of
-- another mapper version last wrote, so the next import treats them as changed and
-- rewrites them through their target (a row a user changed since stays as it is, as
-- for any changed hash). Returns how many records it cleared.
create or replace function ${fn("reapply_import_records")}(tenant ${id}, source text, mapper_version text, entity text default null)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_count integer;
begin
  update ${records} x set ${x("contentHash")} = ''
  where x.${x("tenant")} = reapply_import_records.tenant and x.${x("source")} = reapply_import_records.source
    and (reapply_import_records.entity is null or x.${x("entity")} = reapply_import_records.entity)
    and x.${x("contentHash")} <> ''
    and (select r.${r("mapperVersion")} from ${runs} r where r.${r("id")} = x.${x("lastRun")}) is distinct from reapply_import_records.mapper_version;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(`${fn("reapply_import_records")}(${id}, text, text, text)`)}

-- The record map of a source as { entity, scope, key, role, hash, subjectType,
-- subjectId }, one object per record in key order, so a caller can compare what the
-- source sends with what was imported without reading the rows.
create or replace function ${fn("export_import_hashes")}(tenant ${id}, source text, entity text default null)
returns setof jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('entity', x.${x("entity")}, 'scope', x.${x("scope")}, 'key', x.${x("externalKey")}, 'role', x.${x("role")},
    'hash', x.${x("contentHash")}, 'subjectType', x.${x("subjectType")}, 'subjectId', x.${x("subjectId")})
  from ${records} x
  where x.${x("tenant")} = export_import_hashes.tenant and x.${x("source")} = export_import_hashes.source
    and (export_import_hashes.entity is null or x.${x("entity")} = export_import_hashes.entity)
  order by x.${x("entity")}, x.${x("scope")}, x.${x("externalKey")}, x.${x("role")}
$$;
${serviceGrant(`${fn("export_import_hashes")}(${id}, text, text)`)}

-- Keyset-paginated record map of a source as typed columns, avoiding jsonb
-- construction and unbounded scans on large imports.
drop function if exists ${fn("export_import_hashes_page")}(${id}, text, text, text, text, text, text, integer);
create or replace function ${fn("export_import_hashes_page")}(
  p_tenant_id ${id},
  p_source text,
  p_entity text default null,
  p_role text default null,
  p_after_entity text default null,
  p_after_scope text default null,
  p_after_key text default null,
  p_limit integer default 1000,
  p_after_role text default null
)
returns table (
  entity text,
  scope text,
  external_key text,
  role text,
  content_hash text,
  subject_type text,
  subject_id text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    x.${x("entity")} as entity,
    x.${x("scope")} as scope,
    x.${x("externalKey")} as external_key,
    x.${x("role")} as role,
    x.${x("contentHash")} as content_hash,
    x.${x("subjectType")} as subject_type,
    x.${x("subjectId")} as subject_id
  from ${records} x
  where x.${x("tenant")} = export_import_hashes_page.p_tenant_id
    and x.${x("source")} = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x.${x("entity")} = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x.${x("role")} = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (
        export_import_hashes_page.p_after_role is not null
        and (x.${x("entity")}, x.${x("scope")}, x.${x("externalKey")}, x.${x("role")}) > (
          export_import_hashes_page.p_after_entity,
          coalesce(export_import_hashes_page.p_after_scope, ''),
          coalesce(export_import_hashes_page.p_after_key, ''),
          export_import_hashes_page.p_after_role
        )
      )
      or (
        export_import_hashes_page.p_after_role is null
        and (x.${x("entity")}, x.${x("scope")}, x.${x("externalKey")}) > (
          export_import_hashes_page.p_after_entity,
          coalesce(export_import_hashes_page.p_after_scope, ''),
          coalesce(export_import_hashes_page.p_after_key, '')
        )
      )
    )
  order by x.${x("entity")}, x.${x("scope")}, x.${x("externalKey")}, x.${x("role")}
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$$;
${serviceGrant(`${fn("export_import_hashes_page")}(${id}, text, text, text, text, text, text, integer, text)`)}
`;
}

/** The contract entries of the hash functions. */
export const HASH_CONTRACT = [
  {
    name: "reapply_import_records",
    args: ["{id}", "text", "text", "text"],
    returns: "integer",
  },
  {
    name: "export_import_hashes",
    args: ["{id}", "text", "text"],
    returns: "setof jsonb",
  },
  {
    name: "export_import_hashes_page",
    args: [
      "{id}",
      "text",
      "text",
      "text",
      "text",
      "text",
      "text",
      "integer",
      "text",
    ],
    returns: "table",
  },
] as const;
