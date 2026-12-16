import type { BlockSqlContext } from "../context.ts";

import {
  CUSTOM_OBJECT_FILTER_OPS,
  CUSTOM_OBJECT_RANGE_OPS,
} from "../../blocks/custom-objects/field-types.ts";
import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { fail, pageSize, raise, userGrant } from "../shared.ts";
import {
  customObjectAccess,
  keyText,
  sqlList,
} from "./custom-objects-access.ts";

/** The most records one page returns. */
const MAX_PAGE = 200;

/** The most filters and `in` values one list call takes. */
const MAX_FILTERS = 20;
const MAX_IN = 100;

/** The SQL that builds one record's JSON over row `row`. */
function recordJson(ctx: BlockSqlContext, row: string): string {
  const r = (column: string): string => ctx.col("records", column);

  return `jsonb_build_object('id', ${row}.${r("id")}, 'organizationId', ${row}.${r("tenant")}, 'objectId', ${row}.${r("object")}, 'objectKey', ${row}.${r("objectKey")}, 'title', ${row}.${r("title")}, 'data', ${row}.${r("data")}, 'createdBy', ${row}.${r("createdBy")}, 'updatedBy', ${row}.${r("updatedBy")}, 'createdAt', ${row}.${r("createdAt")}, 'updatedAt', ${row}.${r("updatedAt")})`;
}

/** `text` as the body of a PL/pgSQL string literal. */
const literal = (text: string): string => text.replaceAll("'", "''");

/**
 * The record functions: create, change and delete a record of an object, read
 * one, and list them a keyset page at a time with filters on field values and a
 * sort by a field.
 */
export function customObjectRecordFunctions(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
  const access = customObjectAccess(ctx);
  const objects = ctx.table("objects");
  const fields = ctx.table("fields");
  const records = ctx.table("records");
  const indexed = ctx.table("indexValues");
  const o = (column: string): string => ctx.col("objects", column);
  const f = (column: string): string => ctx.col("fields", column);
  const r = (column: string): string => ctx.col("records", column);
  const v = (column: string): string => ctx.col("indexValues", column);
  const writeText = keyText(access.write);
  const readText = keyText(access.read);

  const event = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${r("tenant")}, 'id', ${row}.${r("id")}, 'objectId', ${row}.${r("object")}, 'objectKey', ${row}.${r("objectKey")})`,
      subject: `'custom-object-records/' || ${row}.${r("id")}::text`,
      tenant: `${row}.${r("tenant")}::text`,
      audit: {
        category: "data",
        targetType: "custom_object_record",
        recordId: `${row}.${r("id")}::text`,
        targetLabel: `${row}.${r("title")}`,
      },
    });

  // Loads a live record for a change: locked, readable, writable and unchanged
  // since expected when it is given. A record the caller cannot read is missing.
  const lockRecord = (
    record: string,
    expected: string,
    missing: string,
  ): string => `select * into v_row from ${records} x where x.${r("id")} = ${record} for update;
  if v_row.${r("id")} is null or v_row.${r("archivedAt")} is not null
    or not ${access.can(`v_row.${r("tenant")}`, `v_row.${r("object")}`, access.read)} then
    ${missing}
  end if;
  ${access.require(`v_row.${r("tenant")}`, `v_row.${r("object")}`, access.write, `You need ${writeText} to change this record`)}
  if ${expected} is not null and v_row.${r("updatedAt")} is distinct from ${expected} then
    ${fail(STALE_WRITE, "The record changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;`;

  const notFound = fail(
    "CUSTOM_OBJECT_RECORD_NOT_FOUND",
    "No record has this id",
    "P0002",
  );

  const filterInvalid = (message: string, ...args: string[]): string =>
    raise(message, "22023", "CUSTOM_OBJECT_FILTER_INVALID", ...args);

  const item = recordJson(ctx, "r");
  const base = `${records} r`;
  const byField = `${records} r join ${indexed} s on s.${v("record")} = r.${r("id")} and s.${v("field")} = $6`;
  const live = `r.${r("tenant")} = $1 and r.${r("object")} = $2 and r.${r("archivedAt")} is null`;

  return `
-- Adds a record to the object with key object in tenant. The database checks
-- data against the object's fields. Needs ${writeText}.
create or replace function ${fn("create_custom_object_record")}(tenant ${id}, object text, data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_row ${records};
begin
  select * into v_object from ${objects} x
  where x.${o("tenant")} = create_custom_object_record.tenant and x.${o("key")} = create_custom_object_record.object;
  if v_object.${o("id")} is null or not ${access.can(`v_object.${o("tenant")}`, `v_object.${o("id")}`, access.read)} then
    ${fail("CUSTOM_OBJECT_NOT_FOUND", "The organization has no custom object with this key", "P0002")}
  end if;
  ${access.require(`v_object.${o("tenant")}`, `v_object.${o("id")}`, access.write, `You need ${writeText} to add a record`)}
  insert into ${records} (${r("tenant")}, ${r("object")}, ${r("objectKey")}, ${r("data")}, ${r("createdBy")}, ${r("updatedBy")})
  values (v_object.${o("tenant")}, v_object.${o("id")}, v_object.${o("key")}, coalesce(create_custom_object_record.data, '{}'::jsonb), auth.uid(), auth.uid())
  returning * into v_row;
  ${event("custom_object_record.created", "v_row")}
  return ${recordJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("create_custom_object_record")}(${id}, text, jsonb)`)}

-- Changes the fields data names; a null value clears a field, and fields it
-- leaves out keep their values. expected_version is the updatedAt the caller
-- read.
create or replace function ${fn("update_custom_object_record")}(record uuid, data jsonb, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${records};
begin
  ${lockRecord("update_custom_object_record.record", "update_custom_object_record.expected_version", notFound)}
  if update_custom_object_record.data is null or jsonb_typeof(update_custom_object_record.data) <> 'object' then
    ${raise("data must be a JSON object", "22023", "CUSTOM_OBJECT_DATA_INVALID")}
  end if;
  update ${records} x set
    ${r("data")} = x.${r("data")} || update_custom_object_record.data,
    ${r("updatedBy")} = auth.uid(),
    ${r("updatedAt")} = now()
  where x.${r("id")} = v_row.${r("id")}
  returning * into v_row;
  ${event("custom_object_record.updated", "v_row")}
  return ${recordJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("update_custom_object_record")}(uuid, jsonb, timestamptz)`)}

-- Deletes a record softly: it leaves lists and frees its unique values. false
-- when there is no such live record.
create or replace function ${fn("delete_custom_object_record")}(record uuid, expected_version timestamptz default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${records};
begin
  ${lockRecord("delete_custom_object_record.record", "delete_custom_object_record.expected_version", "return false;")}
  update ${records} x set ${r("archivedAt")} = now(), ${r("updatedBy")} = auth.uid()
  where x.${r("id")} = v_row.${r("id")}
  returning * into v_row;
  ${event("custom_object_record.deleted", "v_row")}
  return true;
end;
$$;
${userGrant(`${fn("delete_custom_object_record")}(uuid, timestamptz)`)}

-- One live record the caller can read, or null.
create or replace function ${fn("get_custom_object_record")}(record uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select ${recordJson(ctx, "x")}
  from ${records} x
  where x.${r("id")} = get_custom_object_record.record and x.${r("archivedAt")} is null
    and ${access.can(`x.${r("tenant")}`, `x.${r("object")}`, access.read)}
$$;
${userGrant(`${fn("get_custom_object_record")}(uuid)`)}

-- A keyset page of the live records of the object with key object in tenant:
-- { items, hasMore, nextCursor }. filters is a list of { field, op, value }
-- with op one of ${CUSTOM_OBJECT_FILTER_OPS.join(", ")}: eq and in match through the
-- GIN index on data, empty matches a field without a value, and ${CUSTOM_OBJECT_RANGE_OPS.join(", ")}
-- need an indexed field. sort is createdAt (the default, newest first), title or
-- an indexed field, direction asc or desc; records without a value for a sort
-- field come last ascending and first descending. q matches the title. after
-- is the nextCursor of the page before. Needs ${readText}.
create or replace function ${fn("list_custom_object_records")}(tenant ${id}, object text, filters jsonb default '[]', sort text default null, direction text default null, after text[] default null, page_size integer default 50, q text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_object ${objects};
  v_field ${fields};
  v_sort ${fields};
  v_filter jsonb;
  v_op text;
  v_ref text;
  v_cast text;
  v_column text;
  v_where text := '';
  v_i integer := 0;
  v_desc boolean;
  v_from text;
  v_value text;
  v_id text;
  v_keyset text := '';
  v_order text;
  v_outer text;
  v_pattern text;
  v_rows jsonb;
  v_more boolean;
  v_last jsonb;
  v_limit integer := ${pageSize("list_custom_object_records.page_size", 50, MAX_PAGE)};
begin
  select * into v_object from ${objects} x
  where x.${o("tenant")} = list_custom_object_records.tenant and x.${o("key")} = list_custom_object_records.object;
  if v_object.${o("id")} is null or not ${access.can(`v_object.${o("tenant")}`, `v_object.${o("id")}`, access.read)} then
    ${fail("CUSTOM_OBJECT_NOT_FOUND", "The organization has no custom object with this key", "P0002")}
  end if;
  if list_custom_object_records.filters is null or jsonb_typeof(list_custom_object_records.filters) <> 'array'
    or jsonb_array_length(list_custom_object_records.filters) > ${String(MAX_FILTERS)} then
    ${filterInvalid(`filters is a list of at most ${String(MAX_FILTERS)} { field, op, value }`)}
  end if;
  for v_filter in select e from jsonb_array_elements(list_custom_object_records.filters) e loop
    select * into v_field from ${fields} x
    where x.${f("object")} = v_object.${o("id")} and x.${f("key")} = v_filter ->> 'field' and x.${f("archivedAt")} is null;
    if v_field.${f("id")} is null then
      ${filterInvalid("%: the object has no such field", "v_filter ->> 'field'")}
    end if;
    v_op := coalesce(v_filter ->> 'op', 'eq');
    v_ref := format('($3 -> %s -> ''value'')', v_i);
    case v_op
      when 'eq' then
        if coalesce(v_filter -> 'value', 'null'::jsonb) = 'null'::jsonb then
          ${filterInvalid("%: eq needs a value; use empty for a field without one", `v_field.${f("key")}`)}
        end if;
        v_where := v_where || format(' and r.${literal(r("data"))} @> jsonb_build_object(%L, %s)', v_field.${f("key")},
          case when v_field.${f("type")} = 'multi_select' then 'jsonb_build_array(' || v_ref || ')' else v_ref end);
      when 'in' then
        if jsonb_typeof(v_filter -> 'value') is distinct from 'array'
          or jsonb_array_length(v_filter -> 'value') not between 1 and ${String(MAX_IN)} then
          ${filterInvalid(`%: in needs a list of 1 to ${String(MAX_IN)} values`, `v_field.${f("key")}`)}
        end if;
        v_where := v_where || format(' and r.${literal(r("data"))} @> any (array(select jsonb_build_object(%L, %s) from jsonb_array_elements(%s) e))', v_field.${f("key")},
          case when v_field.${f("type")} = 'multi_select' then 'jsonb_build_array(e.value)' else 'e.value' end, v_ref);
      when 'empty' then
        if jsonb_typeof(coalesce(v_filter -> 'value', 'true'::jsonb)) <> 'boolean' then
          ${filterInvalid("%: empty takes true or false", `v_field.${f("key")}`)}
        end if;
        v_where := v_where || format(case when coalesce((v_filter ->> 'value')::boolean, true)
          then ' and not (r.${literal(r("data"))} ? %L)' else ' and r.${literal(r("data"))} ? %L' end, v_field.${f("key")});
      when ${sqlList(CUSTOM_OBJECT_RANGE_OPS)} then
        if not v_field.${f("indexed")} then
          ${filterInvalid("%: % needs an indexed field", `v_field.${f("key")}`, "v_op")}
        end if;
        v_column := case when v_field.${f("type")} in ('number', 'money') then '${v("valueNumber")}'
          when v_field.${f("type")} = 'datetime' then '${v("valueAt")}' else '${v("valueText")}' end;
        v_cast := case when v_field.${f("type")} in ('number', 'money') then 'numeric'
          when v_field.${f("type")} = 'datetime' then 'timestamptz' else 'text' end;
        if jsonb_typeof(v_filter -> 'value') not in ('string', 'number')
          or not pg_input_is_valid(v_filter ->> 'value', v_cast) then
          ${filterInvalid("%: % needs a % value", `v_field.${f("key")}`, "v_op", "v_cast")}
        end if;
        v_where := v_where || format(' and exists (select 1 from ${literal(indexed)} w where w.${literal(v("record"))} = r.${literal(r("id"))} and w.${literal(v("field"))} = %L and w.%s %s (%s #>> ''{}'')::%s)',
          v_field.${f("id")}, v_column,
          case v_op when 'gt' then '>' when 'gte' then '>=' when 'lt' then '<' else '<=' end,
          v_ref, v_cast);
      else
        ${filterInvalid(`%: op must be one of ${CUSTOM_OBJECT_FILTER_OPS.join(", ")}`, "v_op")}
    end case;
    v_i := v_i + 1;
  end loop;
  if list_custom_object_records.q is not null and btrim(list_custom_object_records.q) <> '' then
    v_pattern := '%' || replace(replace(replace(btrim(list_custom_object_records.q), '\\', '\\\\'), '%', '\\%'), '_', '\\_') || '%';
    v_where := v_where || ' and r.${literal(r("title"))} ilike $7';
  end if;
  if list_custom_object_records.direction is not null and list_custom_object_records.direction not in ('asc', 'desc') then
    ${filterInvalid("direction must be asc or desc")}
  end if;
  if list_custom_object_records.sort is null or list_custom_object_records.sort in ('createdAt', 'title') then
    v_desc := coalesce(list_custom_object_records.direction, case when list_custom_object_records.sort = 'title' then 'asc' else 'desc' end) = 'desc';
    v_column := case when list_custom_object_records.sort = 'title' then 'r.${literal(r("title"))}' else 'r.${literal(r("createdAt"))}' end;
    v_cast := case when list_custom_object_records.sort = 'title' then 'text' else 'timestamptz' end;
    v_from := '${literal(base)}';
    v_id := 'r.${literal(r("id"))}';
  else
    select * into v_sort from ${fields} x
    where x.${f("object")} = v_object.${o("id")} and x.${f("key")} = list_custom_object_records.sort and x.${f("archivedAt")} is null;
    if v_sort.${f("id")} is null or not v_sort.${f("indexed")} then
      ${filterInvalid("sort must be createdAt, title or an indexed field")}
    end if;
    v_desc := coalesce(list_custom_object_records.direction, 'asc') = 'desc';
    v_column := 's.' || case when v_sort.${f("type")} in ('number', 'money') then '${v("valueNumber")}'
      when v_sort.${f("type")} = 'datetime' then '${v("valueAt")}' else '${v("valueText")}' end;
    v_cast := case when v_sort.${f("type")} in ('number', 'money') then 'numeric'
      when v_sort.${f("type")} = 'datetime' then 'timestamptz' else 'text' end;
    v_from := '${literal(byField)}';
    v_id := 's.${literal(v("record"))}';
  end if;
  if list_custom_object_records.after is not null then
    if cardinality(list_custom_object_records.after) <> 3
      or list_custom_object_records.after[1] not in ('v', 'n')
      or not pg_input_is_valid(list_custom_object_records.after[3], 'uuid')
      or (list_custom_object_records.after[1] = 'v' and not pg_input_is_valid(list_custom_object_records.after[2], v_cast)) then
      ${raise("The cursor is not one a page returned", "22023", "CUSTOM_OBJECT_CURSOR_INVALID")}
    end if;
    v_value := format('$4[2]::%s', v_cast);
    if list_custom_object_records.after[1] = 'n' then
      v_keyset := case when v_desc
        then format(' and ((%1$s is null and %2$s < $4[3]::uuid) or %1$s is not null)', v_column, v_id)
        else format(' and (%1$s is null and %2$s > $4[3]::uuid)', v_column, v_id) end;
    else
      v_keyset := case when v_desc
        then format(' and (%1$s < %3$s or (%1$s = %3$s and %2$s < $4[3]::uuid))', v_column, v_id, v_value)
        else format(' and (%1$s > %3$s or (%1$s = %3$s and %2$s > $4[3]::uuid) or %1$s is null)', v_column, v_id, v_value) end;
    end if;
  end if;
  v_order := case when v_desc then format('%s desc nulls first, %s desc', v_column, v_id)
    else format('%s asc nulls last, %s asc', v_column, v_id) end;
  v_outer := case when v_desc then 'p.sv desc nulls first, p.rid desc' else 'p.sv asc nulls last, p.rid asc' end;
  execute format(
    'select coalesce(jsonb_agg(jsonb_build_object(''item'', p.item, ''key'', p.sv::text, ''id'', p.rid) order by %s), ''[]''::jsonb) from (select ${literal(item)} as item, %s as sv, %s as rid from %s where ${literal(live)}%s%s order by %s limit $5) p',
    v_outer, v_column, v_id, v_from, v_where, v_keyset, v_order)
  into v_rows
  using list_custom_object_records.tenant, v_object.${o("id")}, list_custom_object_records.filters, list_custom_object_records.after, v_limit + 1, v_sort.${f("id")}, v_pattern;
  v_more := jsonb_array_length(v_rows) > v_limit;
  if v_more then
    v_rows := v_rows - v_limit;
  end if;
  v_last := v_rows -> (jsonb_array_length(v_rows) - 1);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e.value -> 'item' order by e.n) from jsonb_array_elements(v_rows) with ordinality e(value, n)), '[]'::jsonb),
    'hasMore', v_more,
    'nextCursor', case when v_more then jsonb_build_array(
      case when v_last ->> 'key' is null then 'n' else 'v' end,
      coalesce(v_last ->> 'key', ''),
      v_last ->> 'id'
    ) end
  );
end;
$$;
${userGrant(`${fn("list_custom_object_records")}(${id}, text, jsonb, text, text, text[], integer, text)`)}
`;
}
