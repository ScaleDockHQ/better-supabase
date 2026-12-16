import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  AUTH_ROLE_SERVICE,
  loadRecordUnguarded,
  permissionGuard,
} from "../record-guard.ts";
import { conflict, fail, userGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/**
 * `names.tables.mappings`: the confirmed answers of a mapping screen, one row
 * per tenant and source.
 */
export const MAPPING_TABLE = {
  name: "import_mappings",
  app: {},
  optionalTable: true,
  omitUnless: { option: "mappingProfiles", value: true },
  lifecycle: { tenant: "tenant", export: true },
  columns: {
    tenant: "tenant_id",
    source: "source",
    mapping: "mapping",
    version: "version",
    updatedBy: "updated_by",
    createdAt: "created_at",
    updatedAt: "updated_at",
  },
} as const;

/** Whether `imports.options.mappingProfiles` turns the stored mappings on. */
function mappingsOn(ctx: BlockSqlContext): boolean {
  const raw: unknown = ctx.option("mappingProfiles");

  if (raw === undefined || raw === false) {
    return false;
  }

  if (raw !== true) {
    throw new TypeError(
      "blocks['imports'].options.mappingProfiles must be true or false",
    );
  }

  return true;
}

/** The contract entries of the mapping functions, when they are on. */
export function mappingContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  if (!mappingsOn(ctx)) {
    return [];
  }

  return [
    { name: "get_import_mapping", args: ["{id}", "text"], returns: "jsonb" },
    {
      name: "save_import_mapping",
      args: ["{id}", "text", "jsonb", "integer"],
      returns: "jsonb",
    },
    {
      name: "delete_import_mapping",
      args: ["{id}", "text", "integer"],
      returns: "boolean",
    },
  ];
}

/**
 * The stored mapping of each tenant's source (ADR 1294): what a user confirmed
 * on a mapping screen, so the next run of the source starts from it. Members
 * with the imports manage permission read and write it through the functions;
 * `version` rises by one on each save, and a save or delete that names an older
 * version is a conflict, so two editors never overwrite each other.
 */
export function mappingSql(ctx: BlockSqlContext, manage: string): string {
  if (!mappingsOn(ctx)) {
    return "";
  }

  const table = ctx.table("mappings");
  const k = ctx.tableName("mappings").name;
  const m = (column: string): string => ctx.col("mappings", column);
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;

  const guard = (tenant: string): string =>
    permissionGuard({
      scope: ctx.scope,
      tenant,
      permission: manage,
      service: AUTH_ROLE_SERVICE,
      refused: fail("IMPORT_FORBIDDEN", "not allowed to manage imports"),
    });

  const answer = (row: string): string =>
    `jsonb_build_object('organizationId', ${row}.${m("tenant")}, 'source', ${row}.${m("source")}, 'mapping', ${row}.${m("mapping")}, 'version', ${row}.${m("version")}, 'updatedBy', ${row}.${m("updatedBy")}, 'createdAt', ${row}.${m("createdAt")}, 'updatedAt', ${row}.${m("updatedAt")})`;

  const changed = conflict(
    "IMPORT_MAPPING_CHANGED",
    "the mapping changed since it was read; read it again",
  );

  const record = (verb: "created" | "updated" | "deleted", name: string) =>
    ctx.record({
      type: `import_mapping.${verb}`,
      payload: `jsonb_build_object('organizationId', ${name}.tenant, 'source', ${name}.source, 'version', v_row.${m("version")})`,
      subject: `'import-mappings/' || ${name}.source`,
      tenant: `${name}.tenant`,
      audit: {
        category: "configuration",
        targetType: "import_mapping",
        recordId: `${name}.source`,
      },
    });

  return `
create table if not exists ${table} (
  ${m("tenant")} ${id} not null,
  ${m("source")} text not null check (length(${m("source")}) between 1 and 200),
  ${m("mapping")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${m("mapping")}) = 'object'),
  ${m("version")} integer not null default 1,
  ${m("updatedBy")} uuid,
  ${m("createdAt")} timestamptz not null default now(),
  ${m("updatedAt")} timestamptz not null default now(),
  primary key (${m("tenant")}, ${m("source")})
);
${lockModuleTable(ctx, "mappings", { read: true })}
${renderPolicy(
  makePolicy({
    table,
    name: sqlIdent(`${k}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(m("tenant"), manage),
  }),
  { target: table },
)}

-- The stored mapping of a tenant's source, or null when none is saved.
create or replace function ${fn("get_import_mapping")}(tenant ${id}, source text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${table};
begin
  ${guard("get_import_mapping.tenant")}
  ${loadRecordUnguarded(
    `select * into v_row from ${table} x
  where x.${m("tenant")} = get_import_mapping.tenant and x.${m("source")} = get_import_mapping.source;`,
    "return null;",
    "organization argument",
  )}
  return ${answer("v_row")};
end;
$$;
${userGrant(`${fn("get_import_mapping")}(${id}, text)`)}

-- Saves the mapping of a tenant's source. expected_version is the version the
-- caller read, or null for a source with no mapping yet; any other stored
-- version is IMPORT_MAPPING_CHANGED (409). Returns the saved row.
create or replace function ${fn("save_import_mapping")}(tenant ${id}, source text, mapping jsonb, expected_version integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${table};
begin
  ${guard("save_import_mapping.tenant")}
  if coalesce(length(save_import_mapping.source), 0) not between 1 and 200 or jsonb_typeof(save_import_mapping.mapping) is distinct from 'object' then
    ${fail("IMPORT_ITEM_INVALID", "a mapping needs a source of 1 to 200 characters and a mapping object", "22023")}
  end if;
  if save_import_mapping.expected_version is null then
    insert into ${table} as x (${m("tenant")}, ${m("source")}, ${m("mapping")}, ${m("updatedBy")})
    values (save_import_mapping.tenant, save_import_mapping.source, save_import_mapping.mapping, auth.uid())
    on conflict (${m("tenant")}, ${m("source")}) do nothing
    returning x.* into v_row;
    if v_row.${m("source")} is null then
      ${changed}
    end if;
    ${record("created", "save_import_mapping")}
  else
    update ${table} x set ${m("mapping")} = save_import_mapping.mapping, ${m("version")} = x.${m("version")} + 1,
      ${m("updatedBy")} = auth.uid(), ${m("updatedAt")} = now()
    where x.${m("tenant")} = save_import_mapping.tenant and x.${m("source")} = save_import_mapping.source
      and x.${m("version")} = save_import_mapping.expected_version
    returning x.* into v_row;
    if v_row.${m("source")} is null then
      ${changed}
    end if;
    ${record("updated", "save_import_mapping")}
  end if;
  return ${answer("v_row")};
end;
$$;
${userGrant(`${fn("save_import_mapping")}(${id}, text, jsonb, integer)`)}

-- Deletes the mapping of a tenant's source at expected_version. False when
-- none is stored; IMPORT_MAPPING_CHANGED (409) when another version is.
create or replace function ${fn("delete_import_mapping")}(tenant ${id}, source text, expected_version integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${table};
begin
  ${guard("delete_import_mapping.tenant")}
  delete from ${table} x
  where x.${m("tenant")} = delete_import_mapping.tenant and x.${m("source")} = delete_import_mapping.source
    and x.${m("version")} = delete_import_mapping.expected_version
  returning x.* into v_row;
  if v_row.${m("source")} is null then
    if exists (select 1 from ${table} x where x.${m("tenant")} = delete_import_mapping.tenant and x.${m("source")} = delete_import_mapping.source) then
      ${changed}
    end if;
    return false;
  end if;
  ${record("deleted", "delete_import_mapping")}
  return true;
end;
$$;
${userGrant(`${fn("delete_import_mapping")}(${id}, text, integer)`)}
`;
}
