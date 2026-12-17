import type { ReportEntity } from "../../core/report-definition.ts";
import type { BlockSqlContext } from "../context.ts";

import {
  REPORT_AGGREGATES_BY_TYPE,
  REPORT_BUCKETS,
  REPORT_DEFAULT_LIMIT,
  REPORT_MAX_FILTER_DEPTH,
  REPORT_MAX_FILTER_NODES,
  REPORT_MAX_GROUPINGS,
  REPORT_MAX_LIMIT,
  REPORT_MAX_MEASURES,
  REPORT_OPERATOR_ARITY,
  REPORT_OPERATORS,
  columnOf,
} from "../../core/report-definition.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { fail, quotedTable, SERVICE_CALLER, userGrant } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

const literal = (value: string | number | boolean | null): string =>
  value === null
    ? "null"
    : typeof value === "string"
      ? sqlString(value)
      : String(value);

/** The configuration of one entity as the compile function reads it. */
export function entityConfig(
  entity: ReportEntity,
  where: Readonly<Record<string, string | number | boolean | null>>,
): Record<string, unknown> {
  const fixed = Object.entries(where).map(([name, value]) =>
    value === null
      ? `t.${sqlIdent(name)} is null`
      : `t.${sqlIdent(name)} = ${literal(value)}`,
  );

  return {
    table: quotedTable(entity.table),
    tenant: entity.tenant ?? "organization_id",
    tz: entity.tz ?? "UTC",
    label: entity.label ?? null,
    permission: entity.permission ?? null,
    where: fixed,
    columns: Object.fromEntries(
      Object.entries(entity.columns).map(([name, column]) => [
        name,
        columnOf(column).type,
      ]),
    ),
  };
}

const json = (value: unknown): string =>
  `${sqlString(JSON.stringify(value))}::jsonb`;

/**
 * The report functions: `compile_report` turns a stored definition into the SQL
 * text that runs it, `run_report` runs that text as the caller, so row level
 * security decides which rows every group counts. Every identifier comes from
 * the declared entities and is quoted, and every value is a quoted literal, so
 * a definition cannot reach another column or table.
 */
export function reportRunFunctions(
  ctx: BlockSqlContext,
  entities: readonly (readonly [ReportEntity, Record<string, unknown>])[],
  maxRows: number,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
  const read = ctx.permission("read", moduleOperations("reports").read);

  const config = Object.fromEntries(
    entities.map(([entity, cfg]) => [entity.key, cfg]),
  );

  const aggregates = json(REPORT_AGGREGATES_BY_TYPE);
  const operators = json(REPORT_OPERATORS);
  const arity = json(REPORT_OPERATOR_ARITY);
  const buckets = json(REPORT_BUCKETS);

  const invalid = (message: string): string =>
    fail("REPORT_DEFINITION_INVALID", message, "22023");

  return `
-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function ${fn("report_literal")}(p_type text, p_value jsonb)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_text text;
  v_match text[];
begin
  if jsonb_typeof(p_value) is null or jsonb_typeof(p_value) not in ('string', 'number', 'boolean') then
    ${invalid("a filter value must be a string, number or boolean")}
  end if;
  v_text := p_value #>> '{}';
  if p_type in ('date', 'timestamp') then
    v_match := regexp_match(v_text, '^today(?:([+-])([0-9]{1,6})(d|w|mo|y))?$');
    if v_match is not null then
      if v_match[1] is null then
        return quote_literal(current_date::text);
      end if;
      return quote_literal((current_date + (case v_match[1] when '-' then -1 else 1 end * v_match[2]::integer)
        * case v_match[3] when 'd' then interval '1 day' when 'w' then interval '7 days' when 'mo' then interval '1 month' else interval '1 year' end)::date::text);
    end if;
    if v_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}([T ][0-9:.+Zz-]*)?$' then
      ${invalid("a date filter value must be yyyy-mm-dd or a token such as today-7d")}
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      ${invalid("a number filter value must be a number")}
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      ${invalid("a boolean filter value must be true or false")}
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
${userGrant(`${fn("report_literal")}(text, jsonb)`)}

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function ${fn("report_filter_sql")}(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := ${operators};
  v_arity constant jsonb := ${arity};
  v_parts text[] := array[]::text[];
  v_child jsonb;
  v_field text;
  v_ctype text;
  v_op text;
  v_kind text;
  v_val jsonb;
  v_col text;
  v_lit text;
  v_lit2 text;
  v_expr text;
  v_text text;
begin
  if p_depth > ${String(REPORT_MAX_FILTER_DEPTH)} then
    ${invalid(`a filter nests at most ${String(REPORT_MAX_FILTER_DEPTH)} groups deep`)}
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    ${invalid("a filter node must be an object")}
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      ${invalid("a filter group needs a combinator of and or or, and a list of rules")}
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || ${fn("report_filter_sql")}(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    ${invalid("a filter rule needs a path of one column")}
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    ${fail("REPORT_FIELD_UNKNOWN", "a filter names a column that the report entity does not open up", "22023")}
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    ${invalid("this operator does not apply to the column's type")}
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := ${fn("report_literal")}(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      ${invalid("this operator needs a list of 1 to 100 values")}
    end if;
    select string_agg(${fn("report_literal")}(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      ${invalid("this operator needs two values")}
    end if;
    v_lit := ${fn("report_literal")}(v_ctype, v_val -> 0);
    v_lit2 := ${fn("report_literal")}(v_ctype, v_val -> 1);
  end if;
  if v_op in ('contains', 'not_contains', 'starts_with', 'ends_with') then
    v_text := replace(replace(replace(p_node -> 'value' #>> '{}', chr(92), chr(92) || chr(92)), '%', chr(92) || '%'), '_', chr(92) || '_');
  end if;
  if v_ctype = 'timestamp' and v_op in ('is', 'is_not') then
    v_col := '(' || v_col || ' at time zone ' || quote_literal(p_cfg ->> 'tz') || ')::date';
    v_lit := v_lit || '::date';
  end if;
  v_expr := case v_op
    when 'empty' then case when v_ctype = 'text' then '(' || v_col || ' is null or ' || v_col || ' = ' || quote_literal('') || ')' else v_col || ' is null' end
    when 'not_empty' then case when v_ctype = 'text' then '(' || v_col || ' is not null and ' || v_col || ' <> ' || quote_literal('') || ')' else v_col || ' is not null' end
    when 'is' then v_col || ' = ' || v_lit
    when 'eq' then v_col || ' = ' || v_lit
    when 'is_not' then v_col || ' is distinct from ' || v_lit
    when 'neq' then v_col || ' is distinct from ' || v_lit
    when 'gt' then v_col || ' > ' || v_lit
    when 'is_after' then v_col || ' > ' || v_lit
    when 'gte' then v_col || ' >= ' || v_lit
    when 'is_on_or_after' then v_col || ' >= ' || v_lit
    when 'lt' then v_col || ' < ' || v_lit
    when 'is_before' then v_col || ' < ' || v_lit
    when 'lte' then v_col || ' <= ' || v_lit
    when 'is_on_or_before' then v_col || ' <= ' || v_lit
    when 'between' then v_col || ' between ' || v_lit || ' and ' || v_lit2
    when 'not_between' then 'not coalesce(' || v_col || ' between ' || v_lit || ' and ' || v_lit2 || ', false)'
    when 'is_any_of' then v_col || ' in (' || v_lit || ')'
    when 'is_none_of' then 'not coalesce(' || v_col || ' in (' || v_lit || '), false)'
    when 'contains' then v_col || '::text ilike ' || quote_literal('%' || v_text || '%')
    when 'not_contains' then 'not coalesce(' || v_col || '::text ilike ' || quote_literal('%' || v_text || '%') || ', false)'
    when 'starts_with' then v_col || '::text ilike ' || quote_literal(v_text || '%')
    when 'ends_with' then v_col || '::text ilike ' || quote_literal('%' || v_text)
  end;
  if v_expr is null then
    ${invalid("this operator is not supported")}
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
${userGrant(`${fn("report_filter_sql")}(jsonb, jsonb, integer)`)}

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function ${fn("compile_report")}(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := ${json(config)};
  v_aggs constant jsonb := ${aggregates};
  v_buckets constant jsonb := ${buckets};
  v_cfg jsonb;
  v_cols jsonb;
  v_entity text;
  v_where text[];
  v_item jsonb;
  v_kind text;
  v_field text;
  v_ctype text;
  v_bucket text;
  v_agg text;
  v_key text;
  v_col text;
  v_expr text;
  v_keys text[] := array[]::text[];
  v_aliases jsonb := '{}'::jsonb;
  v_selects text[] := array[]::text[];
  v_group_aliases text[] := array[]::text[];
  v_rows text[] := array[]::text[];
  v_columns text[] := array[]::text[];
  v_values text[] := array[]::text[];
  v_totals text[] := array[]::text[];
  v_meta jsonb := '[]'::jsonb;
  v_order text[] := array[]::text[];
  v_limit integer;
  v_i integer;
  v_n integer := 0;
  v_m integer := 0;
  v_from text;
  v_condition text;
  v_base text;
begin
  if jsonb_typeof(v_def) is distinct from 'object' then
    ${invalid("a definition must be an object")}
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    ${fail("REPORT_ENTITY_UNKNOWN", "no report entity has this key", "22023")}
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and ${String(REPORT_MAX_MEASURES)} then
    ${invalid(`a definition needs 1 to ${String(REPORT_MAX_MEASURES)} measures`)}
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > ${String(REPORT_MAX_GROUPINGS)} then
    ${invalid(`rows and columns together have at most ${String(REPORT_MAX_GROUPINGS)} groupings`)}
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    ${invalid("rows and columns must be lists")}
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        ${fail("REPORT_FIELD_UNKNOWN", "a grouping names a column that the report entity does not open up", "22023")}
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          ${invalid("a bucket applies to a date or timestamp column and is one of the known buckets")}
        end if;
        v_expr := case v_ctype
          when 'date' then 'to_char(date_trunc(' || quote_literal(v_bucket) || ', ' || v_col || '), ''YYYY-MM-DD'')'
          else 'to_char(date_trunc(' || quote_literal(v_bucket) || ', ' || v_col || ' at time zone ' || quote_literal(v_cfg ->> 'tz') || '), ''YYYY-MM-DD'')'
        end;
        v_key := v_field || '_' || v_bucket;
      else
        v_expr := v_col;
        v_key := v_field;
      end if;
      v_n := v_n + 1;
      v_keys := v_keys || v_key;
      v_aliases := v_aliases || jsonb_build_object(v_key, 'g' || v_n::text);
      v_selects := v_selects || (v_expr || ' as g' || v_n::text);
      v_group_aliases := v_group_aliases || ('g' || v_n::text);
      if v_kind = 'rows' then
        v_rows := v_rows || ('q.g' || v_n::text);
      else
        v_columns := v_columns || ('q.g' || v_n::text);
      end if;
      v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', case when v_kind = 'rows' then 'row' else 'column' end,
        'field', v_field, 'bucket', v_bucket, 'type', case when v_bucket is null then v_ctype else 'date' end, 'label', coalesce(v_item ->> 'label', v_key));
    end loop;
  end loop;

  for v_item in select e.value from jsonb_array_elements(v_def -> 'measures') e loop
    v_agg := v_item ->> 'agg';
    v_field := v_item ->> 'field';
    if v_agg is null or v_agg not in ('count', 'count_distinct', 'sum', 'avg', 'min', 'max') then
      ${invalid("a measure needs an aggregate: count, count_distinct, sum, avg, min or max")}
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        ${invalid("this aggregate needs a column")}
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        ${fail("REPORT_FIELD_UNKNOWN", "a measure names a column that the report entity does not open up", "22023")}
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        ${invalid("this aggregate does not apply to the column's type")}
      end if;
      v_col := 't.' || quote_ident(v_field);
      v_expr := case v_agg
        when 'count' then 'count(' || v_col || ')'
        when 'count_distinct' then 'count(distinct ' || v_col || ')'
        else v_agg || '(' || v_col || ')'
      end;
      v_key := coalesce(v_item ->> 'key', v_field || '_' || v_agg);
    end if;
    if v_key !~ '^[a-z][a-z0-9_]{0,62}$' or v_key = any (v_keys) then
      ${invalid("a grouping or measure key is not a plain name, or is used twice")}
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, ${String(REPORT_DEFAULT_LIMIT)});
  if v_limit < 1 or v_limit > least(${String(REPORT_MAX_LIMIT)}, ${String(maxRows)}) then
    ${invalid(`limit must be from 1 to ${String(Math.min(REPORT_MAX_LIMIT, maxRows))}`)}
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        ${invalid("a sort names a grouping or measure key")}
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        ${invalid("a sort direction is asc or desc")}
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    ${invalid("sort must be a list")}
  end if;
  foreach v_key in array v_group_aliases loop
    v_order := v_order || ('q.' || v_key || ' asc nulls last');
  end loop;

  v_from := (v_cfg ->> 'table') || ' t';
  v_where := array['t.' || quote_ident(v_cfg ->> 'tenant') || ' = ' || quote_nullable(compile_report.tenant)];
  select v_where || coalesce(array_agg(e.value), array[]::text[]) into v_where from jsonb_array_elements_text(v_cfg -> 'where') e;
  v_base := array_to_string(v_where, ' and ');
  if v_def ? 'filter' and jsonb_typeof(v_def -> 'filter') <> 'null' then
    select count(*) into v_i from jsonb_path_query(v_def -> 'filter', 'strict $.**.type');
    if v_i > ${String(REPORT_MAX_FILTER_NODES)} then
      ${invalid(`a filter has at most ${String(REPORT_MAX_FILTER_NODES)} nodes`)}
    end if;
    v_where := v_where || ${fn("report_filter_sql")}(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || ${fn("report_filter_sql")}(v_cfg, compile_report.extra_filter, 1);
  end if;
  v_condition := array_to_string(v_where, ' and ');

  return jsonb_build_object(
    'entity', v_entity,
    'permission', v_cfg -> 'permission',
    'limit', v_limit,
    'columns', v_meta,
    'cells', 'select coalesce(jsonb_agg(jsonb_build_object(''rows'', jsonb_build_array(' || coalesce(nullif(array_to_string(v_rows, ', '), ''), '') || '), ''columns'', jsonb_build_array(' || coalesce(nullif(array_to_string(v_columns, ', '), ''), '') || '), ''values'', jsonb_build_object(' || array_to_string(v_values, ', ') || '))' || case when cardinality(v_order) > 0 then ' order by ' || array_to_string(v_order, ', ') else '' end || '), ''[]''::jsonb) from (select ' || array_to_string(v_selects, ', ') || ' from ' || v_from || ' where ' || v_condition
      || case when cardinality(v_group_aliases) > 0 then ' group by ' || (select string_agg(i::text, ', ') from generate_series(1, cardinality(v_group_aliases)) i) else '' end
      || ' limit ' || (v_limit + 1)::text || ') q',
    'totals', 'select jsonb_build_object(' || array_to_string(v_totals, ', ') || ') from ' || v_from || ' where ' || v_condition,
    'matched', 'select exists (select 1 from ' || v_from || ' where ' || v_condition || ')',
    'any', 'select exists (select 1 from ' || v_from || ' where ' || v_base || ')'
  );
end;
$$;
${userGrant(`${fn("compile_report")}(jsonb, text, jsonb)`)}

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function ${fn("check_report_definition")}(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform ${fn("compile_report")}(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
${userGrant(`${fn("check_report_definition")}(jsonb)`)}

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function ${fn("run_report")}(tenant ${id}, definition jsonb, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_compiled jsonb;
  v_cells jsonb;
  v_totals jsonb;
  v_limit integer;
  v_count integer;
  v_matched boolean := true;
  v_any boolean := true;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("run_report.tenant", read)}) then
    ${fail("REPORT_FORBIDDEN", "you cannot run reports in this organization")}
  end if;
  v_compiled := ${fn("compile_report")}(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (${SERVICE_CALLER} or ${ctx.scope.can("run_report.tenant", "v_compiled ->> 'permission'")}) then
    ${fail("REPORT_ENTITY_FORBIDDEN", "you cannot report on this entity in this organization")}
  end if;
  v_limit := (v_compiled ->> 'limit')::integer;
  execute v_compiled ->> 'cells' into v_cells;
  execute v_compiled ->> 'totals' into v_totals;
  v_count := jsonb_array_length(v_cells);
  -- An ungrouped run answers one cell even over no rows, so a run of at most
  -- one cell asks whether any row matched, and then whether the filters
  -- excluded them all.
  if v_count <= 1 then
    execute v_compiled ->> 'matched' into v_matched;
    if not v_matched then
      execute v_compiled ->> 'any' into v_any;
    end if;
  end if;
  if v_count > v_limit then
    select coalesce(jsonb_agg(e.value order by e.ordinality), '[]'::jsonb) into v_cells
      from jsonb_array_elements(v_cells) with ordinality e(value, ordinality) where e.ordinality <= v_limit;
  end if;
  return jsonb_build_object(
    'entity', v_compiled -> 'entity',
    'columns', v_compiled -> 'columns',
    'cells', v_cells,
    'totals', coalesce(v_totals, '{}'::jsonb),
    'rowCount', jsonb_array_length(v_cells),
    'truncated', v_count > v_limit,
    'empty', case when v_matched then null when v_any then 'filtered' else 'no_rows' end
  );
end;
$$;
${userGrant(`${fn("run_report")}(${id}, jsonb, jsonb)`)}
`;
}
