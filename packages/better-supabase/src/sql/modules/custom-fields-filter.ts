import type { BlockSqlContext } from "../context.ts";
import type { ListSortKey } from "../list-template.ts";
import type { Subject } from "../subjects.ts";

import { sqlString } from "../../core/template.ts";
import { filterSet } from "../list-template.ts";
import { fail, userGrant } from "../shared.ts";
import { scopesOn } from "./custom-fields-packs.ts";
import { scopeMatch } from "./custom-fields-scope.ts";

/** The sort names a list that takes custom fields adds. */
export const FIELD_SORTS = ["field", "fieldNumber"] as const;

/** The helpers a list calls to read custom field values (ADR 1326). */
export const FIELD_LIST_FUNCTIONS = [
  { name: "field_filter_subjects", args: ["{id}", "text", "jsonb"] },
  { name: "field_sort_definition", args: ["{id}", "text", "text"] },
  { name: "field_sort_value", args: ["{id}", "text", "text", "uuid"] },
] as const;

/**
 * Whether a list can read custom field values: the normalized layout and a
 * values table that names its definition.
 */
export function fieldListsOn(own: BlockSqlContext): boolean {
  return (
    own.mode !== "custom" &&
    own.text("layout", "normalized") === "normalized" &&
    own.has("values", "definition")
  );
}

/**
 * The definer functions a list reads custom fields through. The definitions and
 * values tables answer only to the block's own functions, so a list that runs
 * as the caller can't read them; these check `custom_fields.read` and leave
 * sensitive and encrypted fields out, so a list never shows a value
 * `get_field_values` would hide.
 */
export function fieldListFunctions(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
  read: string,
): string {
  if (!fieldListsOn(ctx)) {
    return "";
  }

  const definitions = ctx.table("definitions");
  const values = ctx.table("values");
  const v = (logical: string): string => ctx.col("values", logical);
  const d = (logical: string): string => ctx.col("definitions", logical);

  const hidden = [
    `not d.${d("sensitive")}`,
    ...(ctx.has("definitions", "encrypted")
      ? [`not coalesce(d.${d("encrypted")}, false)`]
      : []),
  ].join(" and ");

  const allowed = (tenant: string): string =>
    `(auth.role() = 'service_role' or ${ctx.scope.can(tenant, read)})`;

  return `
-- The ids of the records of one type whose custom fields hold the values in
-- fields ({ <key>: value or list }, every key must match). Sensitive and
-- encrypted fields never match. A list filters on this instead of reading the
-- tables, which only the block's functions can.
create or replace function ${ctx.fn("field_filter_subjects")}(tenant ${ctx.idType}, subject_type text, fields jsonb)
returns setof text
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${allowed("field_filter_subjects.tenant")} then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to read custom fields")}
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    ${fail("CUSTOM_FIELD_VALUE_INVALID", "fields is an object of field key to value", "22023")}
  end if;
  return query
  select m.subject_id from (
    select y.${v("subjectId")} as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join ${definitions} d on d.${d("tenant")} = field_filter_subjects.tenant
      and d.${d("entity")} = field_filter_subjects.subject_type and d.${d("key")} = f.key and ${hidden}
    join ${values} y on y.${v("definition")} = d.${d("id")}
      and y.${v("tenant")} = field_filter_subjects.tenant
      and y.${v("subjectType")} = field_filter_subjects.subject_type${
        scopesOn(ctx)
          ? `\n      and ${scopeMatch(ctx, subjects, "d", "field_filter_subjects.subject_type", `y.${v("subjectId")}`)}`
          : ""
      }
      and y.${v("valueText")} = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y.${v("subjectId")}
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$$;
${userGrant(`${ctx.fn("field_filter_subjects")}(${ctx.idType}, text, jsonb)`)}

-- The id of the field a list sorts by, or null when the type has no field with
-- this key that a list may show: a sensitive or encrypted field is never one.
create or replace function ${ctx.fn("field_sort_definition")}(tenant ${ctx.idType}, subject_type text, key text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not ${allowed("field_sort_definition.tenant")} then
    ${fail("CUSTOM_FIELD_FORBIDDEN", "not allowed to read custom fields")}
  end if;
  select d.${d("id")} into v_id from ${definitions} d
  where d.${d("tenant")} = field_sort_definition.tenant and d.${d("entity")} = field_sort_definition.subject_type
    and d.${d("key")} = field_sort_definition.key and ${hidden};
  return v_id;
end;
$$;
${userGrant(`${ctx.fn("field_sort_definition")}(${ctx.idType}, text, text)`)}

-- One record's value of a field, for a list that sorts by it. It reads one row
-- through the key of tenant, record type, record id and field, and answers
-- null for a sensitive or encrypted field or a caller who may not read fields.
create or replace function ${ctx.fn("field_sort_value")}(tenant ${ctx.idType}, subject_type text, subject_id text, definition uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select y.${v("valueText")} from ${values} y
  join ${definitions} d on d.${d("id")} = y.${v("definition")}
  where y.${v("tenant")} = field_sort_value.tenant and y.${v("subjectType")} = field_sort_value.subject_type
    and y.${v("subjectId")} = field_sort_value.subject_id and y.${v("definition")} = field_sort_value.definition
    and ${hidden}
    and ${allowed("field_sort_value.tenant")}
  limit 1
$$;
${userGrant(`${ctx.fn("field_sort_value")}(${ctx.idType}, text, text, uuid)`)}
`;
}

/** What a list function adds to read custom field values (ADR 1326). */
export interface FieldListParts {
  /** Declarations for the function's `declare` section. */
  readonly declare: string;
  /** Statements that run before the list body. */
  readonly before: string;
  /** The predicate for `filters.fields`. */
  readonly where: string;
  /** The `field` and `fieldNumber` sorts, over `filters.sortField`. */
  readonly sorts: Readonly<Record<string, readonly ListSortKey[]>>;
}

/**
 * Filter and sort parts for a list over records of one subject type with uuid
 * ids, from the custom-fields module `own`, or undefined when the module has no
 * normalized values table. `filters.fields` is `{ <key>: value | [values] }`: a
 * record matches when each named field holds one of the values (an exact text
 * match). `filters.sort` `field` or `fieldNumber` with `filters.sortField`
 * orders by one field's value. The helpers check `custom_fields.read`, and
 * sensitive and encrypted fields never filter or sort.
 */
export function fieldListParts(
  own: BlockSqlContext,
  args: {
    readonly type: string;
    /** The list's row alias. Default `x`. */
    readonly alias?: string;
    readonly tenant: string;
    readonly id: string;
    /** The tenant argument of the list function, qualified. */
    readonly tenantArg: string;
    readonly idKey: ListSortKey;
    readonly invalid: (message: string) => string;
    readonly filters?: string;
  },
): FieldListParts | undefined {
  if (!fieldListsOn(own)) {
    return undefined;
  }

  const filters = args.filters ?? "v_filters";
  const type = sqlString(args.type);
  const alias = args.alias ?? "x";
  const rowTenant = `${alias}.${args.tenant}`;
  const rowId = `${alias}.${args.id}`;

  const value = `${own.fn("field_sort_value")}(${rowTenant}, ${type}, (${rowId})::text, v_field_sort)`;

  return {
    declare: "v_field_sort uuid;",
    before: `if jsonb_typeof(${filters} -> 'fields') not in ('object', 'null') and ${filterSet("fields", filters)} then
    ${args.invalid("fields is an object of field key to value")}
  end if;
  if ${filters} ->> 'sort' in (${FIELD_SORTS.map((name) => sqlString(name)).join(", ")}) then
    v_field_sort := ${own.fn("field_sort_definition")}(${args.tenantArg}, ${type}, ${filters} ->> 'sortField');
    if v_field_sort is null then
      ${args.invalid(`sortField is the key of a field of ${args.type} that is neither sensitive nor encrypted`)}
    end if;
  end if;`,
    where: `(jsonb_typeof(${filters} -> 'fields') is distinct from 'object' or ${rowId} = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from ${own.fn("field_filter_subjects")}(${args.tenantArg}, ${type}, ${filters} -> 'fields') s)))`,
    sorts: {
      field: [
        { expr: `coalesce(lower(${value}), '')`, dir: "asc", type: "text" },
        args.idKey,
      ],
      fieldNumber: [
        {
          expr: `coalesce(case when ${value} ~ '^-?[0-9]+(\\.[0-9]+)?$' then (${value})::numeric end, '-Infinity'::numeric)`,
          dir: "asc",
          type: "numeric",
        },
        args.idKey,
      ],
    },
  };
}
