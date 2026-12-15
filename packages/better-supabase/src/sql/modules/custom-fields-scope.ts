import type { BlockSqlContext } from "../context.ts";
import type { Subject } from "../subjects.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { AUTH_ROLE_SERVICE, loadRecord, recordGuard } from "../record-guard.ts";
import { fail, quotedTable, userGrant } from "../shared.ts";
import { subjectIdMatches } from "../subjects.ts";
import { definitionJson } from "./custom-fields-list.ts";
import { scopesOn } from "./custom-fields-packs.ts";

type FieldSubjects = readonly (readonly [string, Subject])[];

/** One record type's parent: the scope type and the column that holds its id. */
interface SubjectScope {
  readonly type: string;
  readonly subject: Subject;
  readonly scopes: readonly (readonly [string, string])[];
}

const SCOPE_NAME = /^[a-z][a-z0-9_-]{0,62}$/;
const COLUMN_NAME = /^[a-z_][a-z0-9_]{0,62}$/;

/**
 * `blocks.custom-fields.options.scopes`: record type to scope type to the
 * column of the record's table that holds the parent's id, for example `{ deal:
 * { pipeline: "pipeline_id" } }`. A definition scoped to `pipeline` and one
 * pipeline id applies to the deals whose `pipeline_id` is that id.
 */
function subjectScopes(
  ctx: BlockSqlContext,
  subjects: FieldSubjects,
): readonly SubjectScope[] {
  const raw: unknown = ctx.option("scopes");

  if (raw === undefined) {
    return [];
  }

  const where = "blocks.custom-fields.options.scopes";

  if (!isRecord(raw)) {
    throw new TypeError(
      `${where} must be an object of record type to { scope type: column }`,
    );
  }

  return Object.entries(raw).map(([type, kinds]) => {
    const subject = subjects.find(([name]) => name === type)?.[1];

    if (subject === undefined) {
      throw new TypeError(
        `${where}.${type}: not a record type of this block. Types: ${subjects.map(([name]) => name).join(", ") || "none"}`,
      );
    }

    if (!isRecord(kinds) || Object.keys(kinds).length === 0) {
      throw new TypeError(
        `${where}.${type} must be an object of scope type to column name`,
      );
    }

    const scopes = Object.entries(kinds).map(([name, column]) => {
      if (!SCOPE_NAME.test(name)) {
        throw new TypeError(
          `${where}.${type}.${name}: a scope type is lower case letters, digits, hyphens and underscores`,
        );
      }

      if (typeof column !== "string" || !COLUMN_NAME.test(column)) {
        throw new TypeError(`${where}.${type}.${name} must be a column name`);
      }

      return [name, column] as const;
    });

    return { type, subject, scopes };
  });
}

/**
 * The boolean expression that holds when the definition `d` applies to the
 * record `type`/`id` (text expressions): it has no scope, or the record's
 * parent column equals the scope id. A scoped definition never applies to a
 * record type without a scope of that kind.
 */
export function scopeMatch(
  ctx: BlockSqlContext,
  subjects: FieldSubjects,
  d: string,
  type: string,
  id: string,
): string {
  const scopeType = `${d}.${ctx.col("definitions", "scopeType")}`;
  const scopeId = `${d}.${ctx.col("definitions", "scopeId")}`;
  const scoped = subjectScopes(ctx, subjects);

  if (scoped.length === 0) {
    return `${scopeType} is null`;
  }

  const branches = scoped.map(
    ({ type: name, subject, scopes }) =>
      `when ${sqlString(name)} then exists (select 1 from ${quotedTable(subject.table)} s where ${subjectIdMatches(subject, id)} and (${scopes
        .map(
          ([kind, column]) =>
            `(${scopeType} = ${sqlString(kind)} and s.${sqlIdent(column)}::text = ${scopeId})`,
        )
        .join(" or ")}))`,
  );

  return `(${scopeType} is null or case ${type} ${branches.join(" ")} else false end)`;
}

/**
 * The `alter table` lines for scope columns on a table the module doesn't
 * create.
 */
export function scopeColumns(
  ctx: BlockSqlContext,
  definitions: string,
): string {
  return scopesOn(ctx)
    ? `alter table ${definitions} add column if not exists ${ctx.col("definitions", "scopeType")} text;
alter table ${definitions} add column if not exists ${ctx.col("definitions", "scopeId")} text;
`
    : "";
}

/**
 * `scope_field_definition` and `list_subject_field_definitions`: set or clear a
 * definition's parent scope, and read the definitions that apply to one
 * record.
 */
export function scopeFunctions(
  ctx: BlockSqlContext,
  subjects: FieldSubjects,
  args: {
    readonly definitions: string;
    readonly manage: string;
    readonly read: string;
    readonly rank: string;
  },
): string {
  if (!scopesOn(ctx)) {
    return "";
  }

  const { definitions, manage, read, rank } = args;
  const d = (logical: string): string => ctx.col("definitions", logical);
  const archivable = ctx.has("definitions", "archivedAt");
  const scoped = subjectScopes(ctx, subjects);
  const notFound = fail("CUSTOM_FIELD_NOT_FOUND", "field not found", "P0002");

  const allowed =
    scoped.length === 0
      ? "false"
      : `case v_entity ${scoped
          .map(
            ({ type, scopes }) =>
              `when ${sqlString(type)} then scope_field_definition.scope_type = any(array[${scopes.map(([kind]) => sqlString(kind)).join(", ")}])`,
          )
          .join(" ")} else false end`;

  const order =
    rank === "" ? `d.${d("key")}` : `d.${rank} collate "C", d.${d("key")}`;

  return `
-- Scopes a field to one parent record, such as one pipeline or one project, so
-- it applies only to the records of that parent. Both arguments null makes it
-- tenant-wide again. The record type must declare the scope type in
-- blocks.custom-fields.options.scopes.
create or replace function ${ctx.fn("scope_field_definition")}(definition uuid, scope_type text, scope_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant ${ctx.idType};
  v_entity text;
  v_before text;
begin
  ${loadRecord(
    `select d.${d("tenant")}, d.${d("entity")} into v_tenant, v_entity from ${definitions} d where d.${d("id")} = scope_field_definition.definition;`,
    notFound,
    recordGuard({
      scope: ctx.scope,
      tenant: "v_tenant",
      read,
      write: manage,
      missing: notFound,
      forbidden: fail(
        "CUSTOM_FIELD_FORBIDDEN",
        "not allowed to manage custom fields",
      ),
      service: AUTH_ROLE_SERVICE,
    }),
  )}
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    ${fail("CUSTOM_FIELD_SCOPE_INVALID", "a scope needs both a scope type and a scope id", "22023")}
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      ${fail("CUSTOM_FIELD_SCOPE_INVALID", "a scope needs a scope id", "22023")}
    end if;
    if not (${allowed}) then
      ${fail("CUSTOM_FIELD_SCOPE_INVALID", "this record type has no scope of that type", "22023")}
    end if;
  end if;
  update ${definitions} set ${d("scopeType")} = scope_field_definition.scope_type, ${d("scopeId")} = scope_field_definition.scope_id
  where ${d("id")} = scope_field_definition.definition;
  ${ctx.record({
    type: "field_definition.updated",
    payload: `jsonb_build_object('organizationId', v_tenant, 'id', scope_field_definition.definition, 'entity', v_entity)`,
    subject: `'custom-fields/' || scope_field_definition.definition::text`,
    tenant: "v_tenant",
    audit: false,
  })}
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$$;
${userGrant(`${ctx.fn("scope_field_definition")}(uuid, text, text)`)}

-- The definitions that apply to one record: the tenant-wide ones of its type
-- and the ones scoped to a parent the record belongs to.
create or replace function ${ctx.fn("list_subject_field_definitions")}(tenant ${ctx.idType}, subject_type text, subject_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${definitionJson(ctx, "d", rank)} order by ${order}), '[]'::jsonb)
  from ${definitions} d
  where d.${d("tenant")} = list_subject_field_definitions.tenant
    and d.${d("entity")} = list_subject_field_definitions.subject_type${archivable ? `\n    and d.${d("archivedAt")} is null` : ""}
    and ${scopeMatch(ctx, subjects, "d", "list_subject_field_definitions.subject_type", "list_subject_field_definitions.subject_id")}
    and (auth.role() = 'service_role' or ${ctx.scope.can("list_subject_field_definitions.tenant", read)})
$$;
${userGrant(`${ctx.fn("list_subject_field_definitions")}(${ctx.idType}, text, text)`)}
`;
}
