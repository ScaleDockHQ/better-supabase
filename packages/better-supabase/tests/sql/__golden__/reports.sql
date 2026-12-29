-- ==== alone: schema supabase/schemas/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block reports@1 managed
-- @bsb-hash sha256:153bfe620a3b25dd74f40bbf5ed48bf2431dc4227514490010a56bb145af56d4
-- Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
create table "better_supabase"."reports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_reports_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_reports_description_check check ("description" is null or length("description") <= 2000),
  "entity" text not null,
  "definition" jsonb not null constraint bsb_reports_definition_check check (jsonb_typeof("definition") = 'object' and pg_column_size("definition") <= 65536),
  "visibility" text not null default 'private' constraint bsb_reports_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "reports_tenant_idx" on "better_supabase"."reports" ("tenant_id", "visibility", "name");
create index "reports_owner_idx" on "better_supabase"."reports" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."reports" enable row level security;
revoke all on "better_supabase"."reports" from public, anon, authenticated;
grant select on "better_supabase"."reports" to authenticated;
grant all on "better_supabase"."reports" to service_role;
create policy bsb_reports_read on "better_supabase"."reports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
create table "better_supabase"."report_dashboards" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_report_dashboards_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_report_dashboards_description_check check ("description" is null or length("description") <= 2000),
  "visibility" text not null default 'private' constraint bsb_report_dashboards_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "report_dashboards_tenant_idx" on "better_supabase"."report_dashboards" ("tenant_id", "visibility", "name");
create index "report_dashboards_owner_idx" on "better_supabase"."report_dashboards" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."report_dashboards" enable row level security;
revoke all on "better_supabase"."report_dashboards" from public, anon, authenticated;
grant select on "better_supabase"."report_dashboards" to authenticated;
grant all on "better_supabase"."report_dashboards" to service_role;
create policy bsb_report_dashboards_read on "better_supabase"."report_dashboards"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

create table "better_supabase"."report_panels" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "dashboard_id" uuid not null references "better_supabase"."report_dashboards" ("id") on delete cascade,
  "position" integer not null constraint bsb_report_panels_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_report_panels_kind_check check ("kind" in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie')),
  "title" text not null default '' constraint bsb_report_panels_title_check check (length("title") <= 200),
  "report_id" uuid references "better_supabase"."reports" ("id") on delete cascade,
  "definition" jsonb constraint bsb_report_panels_definition_check check ("definition" is null or jsonb_typeof("definition") = 'object'),
  "options" jsonb not null default '{}'::jsonb constraint bsb_report_panels_options_check check (jsonb_typeof("options") = 'object'),
  "width" integer not null default 6 constraint bsb_report_panels_width_check check ("width" >= 1 and "width" <= 12),
  constraint bsb_report_panels_check check (("report_id" is not null) <> ("definition" is not null)),
  unique ("dashboard_id", "position")
);
create index "report_panels_report_idx" on "better_supabase"."report_panels" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_panels" enable row level security;
revoke all on "better_supabase"."report_panels" from public, anon, authenticated;
grant select on "better_supabase"."report_panels" to authenticated;
grant all on "better_supabase"."report_panels" to service_role;
create policy bsb_report_panels_read on "better_supabase"."report_panels"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and exists (select 1 from "better_supabase"."report_dashboards" z where z."id" = "dashboard_id"));

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
create table "better_supabase"."report_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "report_id" uuid references "better_supabase"."reports" ("id") on delete set null,
  "definition" jsonb not null constraint bsb_report_exports_definition_check check (jsonb_typeof("definition") = 'object'),
  "extra_filter" jsonb,
  "format" text not null constraint bsb_report_exports_format_check check ("format" in ('csv', 'json')),
  "status" text not null default 'queued' constraint bsb_report_exports_status_check check ("status" in ('queued', 'running', 'done', 'failed')),
  "requested_by" uuid references auth.users (id) on delete set null,
  "row_count" integer,
  "file_path" text,
  "error" text constraint bsb_report_exports_error_check check ("error" is null or length("error") <= 2000),
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "report_exports_tenant_idx" on "better_supabase"."report_exports" ("tenant_id", "created_at" desc);
create index "report_exports_requester_idx" on "better_supabase"."report_exports" ("requested_by") where "requested_by" is not null;
create index "report_exports_report_idx" on "better_supabase"."report_exports" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_exports" enable row level security;
revoke all on "better_supabase"."report_exports" from public, anon, authenticated;
grant select on "better_supabase"."report_exports" to authenticated;
grant all on "better_supabase"."report_exports" to service_role;
create policy bsb_report_exports_read on "better_supabase"."report_exports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and "requested_by" = (select auth.uid()));


-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function "better_supabase"."report_literal"(p_type text, p_value jsonb)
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
    raise exception 'a filter value must be a string, number or boolean' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a date filter value must be yyyy-mm-dd or a token such as today-7d' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'a number filter value must be a number' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      raise exception 'a boolean filter value must be true or false' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
revoke execute on function "better_supabase"."report_literal"(text, jsonb) from public, anon;
grant execute on function "better_supabase"."report_literal"(text, jsonb) to authenticated, service_role;

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function "better_supabase"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := '{"text":["contains","not_contains","starts_with","ends_with","is","is_not","empty","not_empty","is_any_of","is_none_of"],"number":["eq","neq","gt","gte","lt","lte","between","not_between","empty","not_empty"],"boolean":["is","is_not","empty","not_empty"],"date":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"],"timestamp":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"]}'::jsonb;
  v_arity constant jsonb := '{"contains":"one","not_contains":"one","starts_with":"one","ends_with":"one","is":"one","is_not":"one","empty":"none","not_empty":"none","eq":"one","neq":"one","gt":"one","gte":"one","lt":"one","lte":"one","between":"range","not_between":"range","is_before":"one","is_after":"one","is_on_or_before":"one","is_on_or_after":"one","is_any_of":"many","is_none_of":"many"}'::jsonb;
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
  if p_depth > 6 then
    raise exception 'a filter nests at most 6 groups deep' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    raise exception 'a filter node must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'a filter group needs a combinator of and or or, and a list of rules' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || "better_supabase"."report_filter_sql"(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    raise exception 'a filter rule needs a path of one column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    raise exception 'a filter names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    raise exception 'this operator does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      raise exception 'this operator needs a list of 1 to 100 values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    select string_agg("better_supabase"."report_literal"(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      raise exception 'this operator needs two values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val -> 0);
    v_lit2 := "better_supabase"."report_literal"(v_ctype, v_val -> 1);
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
    raise exception 'this operator is not supported' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
revoke execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function "better_supabase"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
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
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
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
revoke execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function "better_supabase"."check_report_definition"(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform "better_supabase"."compile_report"(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
revoke execute on function "better_supabase"."check_report_definition"(jsonb) from public, anon;
grant execute on function "better_supabase"."check_report_definition"(jsonb) to authenticated, service_role;

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function "better_supabase"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "better_supabase"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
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
revoke execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.write'), false)) then
    raise exception 'saving a report needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a report with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    raise exception 'a report needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  perform "better_supabase"."compile_report"(save_report.definition, save_report.tenant::text, null);
  if v_id is not null then
    select * into v_row from "better_supabase"."reports" where "id" = v_id and "tenant_id" = save_report.tenant for update;
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row."updated_at" is distinct from save_report.expected_version then
      raise exception 'the report changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."reports" set "name" = save_report.name, "description" = save_report.description,
      "entity" = save_report.definition ->> 'entity', "definition" = save_report.definition,
      "visibility" = save_report.visibility, "updated_at" = now()
    where "id" = v_id;
  else
    insert into "better_supabase"."reports" ("tenant_id", "name", "description", "entity", "definition", "visibility", "owner_id")
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'entity', v_row."entity", 'definition', v_row."definition", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report"(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = delete_report.report_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."reports" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report"(uuid) to authenticated, service_role;

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function "better_supabase"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."reports" x where x."id" = get_report.report_id
$$;
revoke execute on function "better_supabase"."get_report"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."reports" x
  where x."tenant_id" = list_reports.tenant and (list_reports.entity is null or x."entity" = list_reports.entity)
$$;
revoke execute on function "better_supabase"."list_reports"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_reports"(uuid, text) to authenticated, service_role;

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function "better_supabase"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  select * into v_row from "better_supabase"."reports" x where x."id" = run_saved_report.report_id;
  if not found then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  return "better_supabase"."run_report"(v_row."tenant_id", v_row."definition", run_saved_report.extra_filter);
end;
$$;
revoke execute on function "better_supabase"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function "better_supabase"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row "better_supabase"."report_dashboards";
  v_panel jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.write'), false)) then
    raise exception 'saving a dashboard needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a dashboard with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    raise exception 'a dashboard needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    raise exception 'panels must be a list of at most 50 panels' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie') then
      raise exception 'a panel needs a kind of number, table, pivot, bar, line, area, pie' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if (v_panel ->> 'reportId' is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      raise exception 'a panel names a saved report or holds a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if v_panel ->> 'reportId' is not null and not exists (
      select 1 from "better_supabase"."reports" z where z."id" = (v_panel ->> 'reportId')::uuid and z."tenant_id" = save_report_dashboard.tenant
        and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    ) then
      raise exception 'a panel names a report you cannot see' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      perform "better_supabase"."compile_report"(v_panel -> 'definition', save_report_dashboard.tenant::text, null);
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      raise exception 'a panel''s width is 1 to 12' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
  end loop;
  if v_id is not null then
    select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id and "tenant_id" = save_report_dashboard.tenant for update;
    if not found then
      raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row."updated_at" is distinct from save_report_dashboard.expected_version then
      raise exception 'the dashboard changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."report_dashboards" set "name" = save_report_dashboard.name, "description" = save_report_dashboard.description,
      "visibility" = save_report_dashboard.visibility, "updated_at" = now()
    where "id" = v_id;
    delete from "better_supabase"."report_panels" where "dashboard_id" = v_id;
  else
    insert into "better_supabase"."report_dashboards" ("tenant_id", "name", "description", "visibility", "owner_id")
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into "better_supabase"."report_panels" ("tenant_id", "dashboard_id", "position", "kind", "title", "report_id", "definition", "options", "width")
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> 'reportId')::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_dashboards";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = delete_report_dashboard.dashboard_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."report_dashboards" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) from "better_supabase"."report_dashboards" x where x."id" = get_report_dashboard.dashboard_id
$$;
revoke execute on function "better_supabase"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."report_dashboards" x where x."tenant_id" = list_report_dashboards.tenant
$$;
revoke execute on function "better_supabase"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "better_supabase"."list_report_dashboards"(uuid) to authenticated, service_role;

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function "better_supabase"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash "better_supabase"."report_dashboards";
  v_panel "better_supabase"."report_panels";
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  select * into v_dash from "better_supabase"."report_dashboards" x where x."id" = run_report_dashboard.dashboard_id;
  if not found then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  for v_panel in select * from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id" order by y."position" loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel."definition", (select z."definition" from "better_supabase"."reports" z where z."id" = v_panel."report_id"));
      if v_def is null then
        raise exception 'the panel''s report is gone or hidden from you' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
      end if;
      v_result := "better_supabase"."run_report"(v_dash."tenant_id", v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_panel."id", 'position', v_panel."position", 'kind', v_panel."kind", 'title', v_panel."title", 'reportId', v_panel."report_id", 'definition', v_panel."definition", 'options', v_panel."options", 'width', v_panel."width") || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', jsonb_build_object('id', v_dash."id", 'organizationId', v_dash."tenant_id", 'name', v_dash."name", 'description', v_dash."description", 'visibility', v_dash."visibility", 'ownerId', v_dash."owner_id", 'createdAt', v_dash."created_at", 'updatedAt', v_dash."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id"), '[]'::jsonb)) - 'panels', 'panels', v_out);
end;
$$;
revoke execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function "better_supabase"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row "better_supabase"."report_exports";
  v_report "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_report_export.tenant, 'reports.export'), false)) then
    raise exception 'exporting a report needs the reports.export permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if request_report_export.format is null or request_report_export.format not in ('csv', 'json') then
    raise exception 'format must be csv or json' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    raise exception 'export a saved report or a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if request_report_export.report_id is not null then
    select * into v_report from "better_supabase"."reports" z where z."id" = request_report_export.report_id and z."tenant_id" = request_report_export.tenant
      and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'));
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    v_def := v_report."definition";
  end if;
  perform "better_supabase"."compile_report"(v_def, request_report_export.tenant::text, null);
  insert into "better_supabase"."report_exports" ("tenant_id", "report_id", "definition", "extra_filter", "format", "requested_by")
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  null;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'reportId', x."report_id", 'format', x."format", 'status', x."status", 'requestedBy', x."requested_by", 'rowCount', x."row_count", 'filePath', x."file_path", 'error', x."error", 'createdAt', x."created_at", 'finishedAt', x."finished_at") from "better_supabase"."report_exports" x where x."id" = get_report_export.export_id
$$;
revoke execute on function "better_supabase"."get_report_export"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_export"(uuid) to authenticated, service_role;

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function "better_supabase"."run_report_export"(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  select * into v_row from "better_supabase"."report_exports" x where x."id" = run_report_export.export_id for update;
  if not found then
    raise exception 'no such export' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if v_row."status" not in ('queued', 'running') then
    return jsonb_build_object('id', v_row."id", 'status', v_row."status");
  end if;
  update "better_supabase"."report_exports" set "status" = 'running' where "id" = v_row."id";
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row."requested_by", 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := "better_supabase"."run_report"(v_row."tenant_id", v_row."definition" || jsonb_build_object('limit', 5000), v_row."extra_filter");
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return "better_supabase"."fail_report_export"(v_row."id", coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z."name" into v_name from "better_supabase"."reports" z where z."id" = v_row."report_id";
  return jsonb_build_object('id', v_row."id", 'format', v_row."format", 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."run_report_export"(uuid) to service_role;

create or replace function "better_supabase"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'done', "file_path" = complete_report_export.file_path,
    "row_count" = complete_report_export.row_count, "finished_at" = now(), "error" = null
  where x."id" = complete_report_export.export_id and x."status" = 'running'
  returning * into v_row;
  if not found then
    raise exception 'no running export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "better_supabase"."fail_report_export"(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'failed', "error" = left(coalesce(fail_report_export.message, 'failed'), 2000), "finished_at" = now()
  where x."id" = fail_report_export.export_id and x."status" in ('queued', 'running')
  returning * into v_row;
  if not found then
    raise exception 'no open export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_report_export"(uuid, text) to service_role;

-- The declared entities and their columns, for pickers.
create or replace function "better_supabase"."report_entities"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."report_entities"() from public, anon;
grant execute on function "better_supabase"."report_entities"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."reports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."reports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."reports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."reports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_dashboards" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_dashboards" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_dashboards" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_dashboards" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_panels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_panels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_panels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_panels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_exports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_exports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_exports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_exports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "report_panels_tenant_idx" on "better_supabase"."report_panels" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."reports"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."report_dashboards"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What reports declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_reports"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_reports"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_reports"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block-data reports
-- @bsb-hash sha256:313f8ff81c6572274c0ecb427137a61a7e8c2f0cd9f7bc4103d0517148bb4e7b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block reports@1 managed
-- @bsb-hash sha256:70f4c0cbd37215fce57529e6e19625dede6df67bbdde920494d0b6ae62615a09
-- Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
create table "better_supabase"."reports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_reports_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_reports_description_check check ("description" is null or length("description") <= 2000),
  "entity" text not null,
  "definition" jsonb not null constraint bsb_reports_definition_check check (jsonb_typeof("definition") = 'object' and pg_column_size("definition") <= 65536),
  "visibility" text not null default 'private' constraint bsb_reports_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "reports_tenant_idx" on "better_supabase"."reports" ("tenant_id", "visibility", "name");
create index "reports_owner_idx" on "better_supabase"."reports" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."reports" enable row level security;
revoke all on "better_supabase"."reports" from public, anon, authenticated;
grant select on "better_supabase"."reports" to authenticated;
grant all on "better_supabase"."reports" to service_role;
create policy bsb_reports_read on "better_supabase"."reports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
create table "better_supabase"."report_dashboards" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_report_dashboards_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_report_dashboards_description_check check ("description" is null or length("description") <= 2000),
  "visibility" text not null default 'private' constraint bsb_report_dashboards_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "report_dashboards_tenant_idx" on "better_supabase"."report_dashboards" ("tenant_id", "visibility", "name");
create index "report_dashboards_owner_idx" on "better_supabase"."report_dashboards" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."report_dashboards" enable row level security;
revoke all on "better_supabase"."report_dashboards" from public, anon, authenticated;
grant select on "better_supabase"."report_dashboards" to authenticated;
grant all on "better_supabase"."report_dashboards" to service_role;
create policy bsb_report_dashboards_read on "better_supabase"."report_dashboards"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

create table "better_supabase"."report_panels" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "dashboard_id" uuid not null references "better_supabase"."report_dashboards" ("id") on delete cascade,
  "position" integer not null constraint bsb_report_panels_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_report_panels_kind_check check ("kind" in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie')),
  "title" text not null default '' constraint bsb_report_panels_title_check check (length("title") <= 200),
  "report_id" uuid references "better_supabase"."reports" ("id") on delete cascade,
  "definition" jsonb constraint bsb_report_panels_definition_check check ("definition" is null or jsonb_typeof("definition") = 'object'),
  "options" jsonb not null default '{}'::jsonb constraint bsb_report_panels_options_check check (jsonb_typeof("options") = 'object'),
  "width" integer not null default 6 constraint bsb_report_panels_width_check check ("width" >= 1 and "width" <= 12),
  constraint bsb_report_panels_check check (("report_id" is not null) <> ("definition" is not null)),
  unique ("dashboard_id", "position")
);
create index "report_panels_report_idx" on "better_supabase"."report_panels" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_panels" enable row level security;
revoke all on "better_supabase"."report_panels" from public, anon, authenticated;
grant select on "better_supabase"."report_panels" to authenticated;
grant all on "better_supabase"."report_panels" to service_role;
create policy bsb_report_panels_read on "better_supabase"."report_panels"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and exists (select 1 from "better_supabase"."report_dashboards" z where z."id" = "dashboard_id"));

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
create table "better_supabase"."report_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "report_id" uuid references "better_supabase"."reports" ("id") on delete set null,
  "definition" jsonb not null constraint bsb_report_exports_definition_check check (jsonb_typeof("definition") = 'object'),
  "extra_filter" jsonb,
  "format" text not null constraint bsb_report_exports_format_check check ("format" in ('csv', 'json')),
  "status" text not null default 'queued' constraint bsb_report_exports_status_check check ("status" in ('queued', 'running', 'done', 'failed')),
  "requested_by" uuid references auth.users (id) on delete set null,
  "row_count" integer,
  "file_path" text,
  "error" text constraint bsb_report_exports_error_check check ("error" is null or length("error") <= 2000),
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "report_exports_tenant_idx" on "better_supabase"."report_exports" ("tenant_id", "created_at" desc);
create index "report_exports_requester_idx" on "better_supabase"."report_exports" ("requested_by") where "requested_by" is not null;
create index "report_exports_report_idx" on "better_supabase"."report_exports" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_exports" enable row level security;
revoke all on "better_supabase"."report_exports" from public, anon, authenticated;
grant select on "better_supabase"."report_exports" to authenticated;
grant all on "better_supabase"."report_exports" to service_role;
create policy bsb_report_exports_read on "better_supabase"."report_exports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and "requested_by" = (select auth.uid()));


-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function "better_supabase"."report_literal"(p_type text, p_value jsonb)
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
    raise exception 'a filter value must be a string, number or boolean' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a date filter value must be yyyy-mm-dd or a token such as today-7d' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'a number filter value must be a number' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      raise exception 'a boolean filter value must be true or false' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
revoke execute on function "better_supabase"."report_literal"(text, jsonb) from public, anon;
grant execute on function "better_supabase"."report_literal"(text, jsonb) to authenticated, service_role;

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function "better_supabase"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := '{"text":["contains","not_contains","starts_with","ends_with","is","is_not","empty","not_empty","is_any_of","is_none_of"],"number":["eq","neq","gt","gte","lt","lte","between","not_between","empty","not_empty"],"boolean":["is","is_not","empty","not_empty"],"date":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"],"timestamp":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"]}'::jsonb;
  v_arity constant jsonb := '{"contains":"one","not_contains":"one","starts_with":"one","ends_with":"one","is":"one","is_not":"one","empty":"none","not_empty":"none","eq":"one","neq":"one","gt":"one","gte":"one","lt":"one","lte":"one","between":"range","not_between":"range","is_before":"one","is_after":"one","is_on_or_before":"one","is_on_or_after":"one","is_any_of":"many","is_none_of":"many"}'::jsonb;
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
  if p_depth > 6 then
    raise exception 'a filter nests at most 6 groups deep' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    raise exception 'a filter node must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'a filter group needs a combinator of and or or, and a list of rules' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || "better_supabase"."report_filter_sql"(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    raise exception 'a filter rule needs a path of one column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    raise exception 'a filter names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    raise exception 'this operator does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      raise exception 'this operator needs a list of 1 to 100 values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    select string_agg("better_supabase"."report_literal"(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      raise exception 'this operator needs two values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val -> 0);
    v_lit2 := "better_supabase"."report_literal"(v_ctype, v_val -> 1);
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
    raise exception 'this operator is not supported' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
revoke execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function "better_supabase"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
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
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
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
revoke execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function "better_supabase"."check_report_definition"(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform "better_supabase"."compile_report"(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
revoke execute on function "better_supabase"."check_report_definition"(jsonb) from public, anon;
grant execute on function "better_supabase"."check_report_definition"(jsonb) to authenticated, service_role;

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function "better_supabase"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "better_supabase"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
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
revoke execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.write'), false)) then
    raise exception 'saving a report needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a report with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    raise exception 'a report needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  perform "better_supabase"."compile_report"(save_report.definition, save_report.tenant::text, null);
  if v_id is not null then
    select * into v_row from "better_supabase"."reports" where "id" = v_id and "tenant_id" = save_report.tenant for update;
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row."updated_at" is distinct from save_report.expected_version then
      raise exception 'the report changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."reports" set "name" = save_report.name, "description" = save_report.description,
      "entity" = save_report.definition ->> 'entity', "definition" = save_report.definition,
      "visibility" = save_report.visibility, "updated_at" = now()
    where "id" = v_id;
  else
    insert into "better_supabase"."reports" ("tenant_id", "name", "description", "entity", "definition", "visibility", "owner_id")
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  if v_inserted then
    perform "better_supabase".emit_event('report.created', jsonb_build_object('organizationId', save_report.tenant, 'id', v_id, 'name', save_report.name, 'entity', save_report.definition ->> 'entity', 'visibility', save_report.visibility), 'reports/' || v_id::text, (save_report.tenant)::text, null, 'better-supabase/reports');
  else
    perform "better_supabase".emit_event('report.updated', jsonb_build_object('organizationId', save_report.tenant, 'id', v_id, 'name', save_report.name, 'entity', save_report.definition ->> 'entity', 'visibility', save_report.visibility), 'reports/' || v_id::text, (save_report.tenant)::text, null, 'better-supabase/reports');
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'entity', v_row."entity", 'definition', v_row."definition", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report"(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = delete_report.report_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."reports" where "id" = v_row."id";
  perform "better_supabase".emit_event('report.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id"), 'reports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/reports');
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report"(uuid) to authenticated, service_role;

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function "better_supabase"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."reports" x where x."id" = get_report.report_id
$$;
revoke execute on function "better_supabase"."get_report"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."reports" x
  where x."tenant_id" = list_reports.tenant and (list_reports.entity is null or x."entity" = list_reports.entity)
$$;
revoke execute on function "better_supabase"."list_reports"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_reports"(uuid, text) to authenticated, service_role;

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function "better_supabase"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  select * into v_row from "better_supabase"."reports" x where x."id" = run_saved_report.report_id;
  if not found then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  return "better_supabase"."run_report"(v_row."tenant_id", v_row."definition", run_saved_report.extra_filter);
end;
$$;
revoke execute on function "better_supabase"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function "better_supabase"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row "better_supabase"."report_dashboards";
  v_panel jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.write'), false)) then
    raise exception 'saving a dashboard needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a dashboard with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    raise exception 'a dashboard needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    raise exception 'panels must be a list of at most 50 panels' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie') then
      raise exception 'a panel needs a kind of number, table, pivot, bar, line, area, pie' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if (v_panel ->> 'reportId' is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      raise exception 'a panel names a saved report or holds a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if v_panel ->> 'reportId' is not null and not exists (
      select 1 from "better_supabase"."reports" z where z."id" = (v_panel ->> 'reportId')::uuid and z."tenant_id" = save_report_dashboard.tenant
        and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    ) then
      raise exception 'a panel names a report you cannot see' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      perform "better_supabase"."compile_report"(v_panel -> 'definition', save_report_dashboard.tenant::text, null);
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      raise exception 'a panel''s width is 1 to 12' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
  end loop;
  if v_id is not null then
    select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id and "tenant_id" = save_report_dashboard.tenant for update;
    if not found then
      raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row."updated_at" is distinct from save_report_dashboard.expected_version then
      raise exception 'the dashboard changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."report_dashboards" set "name" = save_report_dashboard.name, "description" = save_report_dashboard.description,
      "visibility" = save_report_dashboard.visibility, "updated_at" = now()
    where "id" = v_id;
    delete from "better_supabase"."report_panels" where "dashboard_id" = v_id;
  else
    insert into "better_supabase"."report_dashboards" ("tenant_id", "name", "description", "visibility", "owner_id")
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into "better_supabase"."report_panels" ("tenant_id", "dashboard_id", "position", "kind", "title", "report_id", "definition", "options", "width")
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> 'reportId')::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  if v_inserted then
    perform "better_supabase".emit_event('report_dashboard.created', jsonb_build_object('organizationId', save_report_dashboard.tenant, 'id', v_id, 'name', save_report_dashboard.name, 'visibility', save_report_dashboard.visibility), 'report-dashboards/' || v_id::text, (save_report_dashboard.tenant)::text, null, 'better-supabase/reports');
  else
    perform "better_supabase".emit_event('report_dashboard.updated', jsonb_build_object('organizationId', save_report_dashboard.tenant, 'id', v_id, 'name', save_report_dashboard.name, 'visibility', save_report_dashboard.visibility), 'report-dashboards/' || v_id::text, (save_report_dashboard.tenant)::text, null, 'better-supabase/reports');
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_dashboards";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = delete_report_dashboard.dashboard_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."report_dashboards" where "id" = v_row."id";
  perform "better_supabase".emit_event('report_dashboard.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id"), 'report-dashboards/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/reports');
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) from "better_supabase"."report_dashboards" x where x."id" = get_report_dashboard.dashboard_id
$$;
revoke execute on function "better_supabase"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."report_dashboards" x where x."tenant_id" = list_report_dashboards.tenant
$$;
revoke execute on function "better_supabase"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "better_supabase"."list_report_dashboards"(uuid) to authenticated, service_role;

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function "better_supabase"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash "better_supabase"."report_dashboards";
  v_panel "better_supabase"."report_panels";
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  select * into v_dash from "better_supabase"."report_dashboards" x where x."id" = run_report_dashboard.dashboard_id;
  if not found then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  for v_panel in select * from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id" order by y."position" loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel."definition", (select z."definition" from "better_supabase"."reports" z where z."id" = v_panel."report_id"));
      if v_def is null then
        raise exception 'the panel''s report is gone or hidden from you' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
      end if;
      v_result := "better_supabase"."run_report"(v_dash."tenant_id", v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_panel."id", 'position', v_panel."position", 'kind', v_panel."kind", 'title', v_panel."title", 'reportId', v_panel."report_id", 'definition', v_panel."definition", 'options', v_panel."options", 'width', v_panel."width") || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', jsonb_build_object('id', v_dash."id", 'organizationId', v_dash."tenant_id", 'name', v_dash."name", 'description', v_dash."description", 'visibility', v_dash."visibility", 'ownerId', v_dash."owner_id", 'createdAt', v_dash."created_at", 'updatedAt', v_dash."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id"), '[]'::jsonb)) - 'panels', 'panels', v_out);
end;
$$;
revoke execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function "better_supabase"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row "better_supabase"."report_exports";
  v_report "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_report_export.tenant, 'reports.export'), false)) then
    raise exception 'exporting a report needs the reports.export permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if request_report_export.format is null or request_report_export.format not in ('csv', 'json') then
    raise exception 'format must be csv or json' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    raise exception 'export a saved report or a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if request_report_export.report_id is not null then
    select * into v_report from "better_supabase"."reports" z where z."id" = request_report_export.report_id and z."tenant_id" = request_report_export.tenant
      and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'));
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    v_def := v_report."definition";
  end if;
  perform "better_supabase"."compile_report"(v_def, request_report_export.tenant::text, null);
  insert into "better_supabase"."report_exports" ("tenant_id", "report_id", "definition", "extra_filter", "format", "requested_by")
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('report_export.requested', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'reportId', v_row."report_id", 'format', v_row."format"), 'report-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/reports');
  perform "better_supabase"."enqueue_job"(queue => 'reports_export', payload => jsonb_build_object('exportId', v_row."id"), dedupe_key => 'reports_export:' || v_row."id"::text, dedupe_running => false);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'reportId', x."report_id", 'format', x."format", 'status', x."status", 'requestedBy', x."requested_by", 'rowCount', x."row_count", 'filePath', x."file_path", 'error', x."error", 'createdAt', x."created_at", 'finishedAt', x."finished_at") from "better_supabase"."report_exports" x where x."id" = get_report_export.export_id
$$;
revoke execute on function "better_supabase"."get_report_export"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_export"(uuid) to authenticated, service_role;

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function "better_supabase"."run_report_export"(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  select * into v_row from "better_supabase"."report_exports" x where x."id" = run_report_export.export_id for update;
  if not found then
    raise exception 'no such export' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if v_row."status" not in ('queued', 'running') then
    return jsonb_build_object('id', v_row."id", 'status', v_row."status");
  end if;
  update "better_supabase"."report_exports" set "status" = 'running' where "id" = v_row."id";
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row."requested_by", 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := "better_supabase"."run_report"(v_row."tenant_id", v_row."definition" || jsonb_build_object('limit', 5000), v_row."extra_filter");
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return "better_supabase"."fail_report_export"(v_row."id", coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z."name" into v_name from "better_supabase"."reports" z where z."id" = v_row."report_id";
  return jsonb_build_object('id', v_row."id", 'format', v_row."format", 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."run_report_export"(uuid) to service_role;

create or replace function "better_supabase"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'done', "file_path" = complete_report_export.file_path,
    "row_count" = complete_report_export.row_count, "finished_at" = now(), "error" = null
  where x."id" = complete_report_export.export_id and x."status" = 'running'
  returning * into v_row;
  if not found then
    raise exception 'no running export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  perform "better_supabase".emit_event('report_export.completed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'reportId', v_row."report_id", 'format', v_row."format", 'rowCount', v_row."row_count"), 'report-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/reports');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "better_supabase"."fail_report_export"(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'failed', "error" = left(coalesce(fail_report_export.message, 'failed'), 2000), "finished_at" = now()
  where x."id" = fail_report_export.export_id and x."status" in ('queued', 'running')
  returning * into v_row;
  if not found then
    raise exception 'no open export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  perform "better_supabase".emit_event('report_export.failed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'reportId', v_row."report_id", 'format', v_row."format", 'error', v_row."error"), 'report-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/reports');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_report_export"(uuid, text) to service_role;

-- The declared entities and their columns, for pickers.
create or replace function "better_supabase"."report_entities"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."report_entities"() from public, anon;
grant execute on function "better_supabase"."report_entities"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."reports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."reports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."reports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."reports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_dashboards" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_dashboards" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_dashboards" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_dashboards" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_panels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_panels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_panels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_panels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_exports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_exports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_exports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_exports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "report_panels_tenant_idx" on "better_supabase"."report_panels" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."reports"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."report_dashboards"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What reports declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_reports"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"},"tables":[
  {"name":"better_supabase.reports","table":"\"better_supabase\".\"reports\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.report_dashboards","table":"\"better_supabase\".\"report_dashboards\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.report_panels","table":"\"better_supabase\".\"report_panels\"","tenant":"tenant_id"},
  {"name":"better_supabase.report_exports","table":"\"better_supabase\".\"report_exports\"","user":"requested_by","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_reports"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_reports"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.reports deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"report","event_prefix":"report"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.report_dashboards deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"report_dashboard","event_prefix":"report_dashboard"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.report_panels deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"report_panel","event_prefix":"report_panel"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.report_exports deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"report_export","event_prefix":"report_export"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block-data reports
-- @bsb-hash sha256:313f8ff81c6572274c0ecb427137a61a7e8c2f0cd9f7bc4103d0517148bb4e7b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block reports@1 managed
-- @bsb-hash sha256:12c338eed567837eb513c884f9f10049058de2bea51adfe9fc048208d9fb78b7
-- Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;

-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
create table "app_private"."reports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_reports_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_reports_description_check check ("description" is null or length("description") <= 2000),
  "entity" text not null,
  "definition" jsonb not null constraint bsb_reports_definition_check check (jsonb_typeof("definition") = 'object' and pg_column_size("definition") <= 65536),
  "visibility" text not null default 'private' constraint bsb_reports_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "reports_tenant_idx" on "app_private"."reports" ("tenant_id", "visibility", "name");
create index "reports_owner_idx" on "app_private"."reports" ("owner_id") where "owner_id" is not null;
alter table "app_private"."reports" enable row level security;
revoke all on "app_private"."reports" from public, anon, authenticated;
grant select on "app_private"."reports" to authenticated;
grant all on "app_private"."reports" to service_role;
create policy bsb_reports_read on "app_private"."reports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
create table "app_private"."report_dashboards" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_report_dashboards_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_report_dashboards_description_check check ("description" is null or length("description") <= 2000),
  "visibility" text not null default 'private' constraint bsb_report_dashboards_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "report_dashboards_tenant_idx" on "app_private"."report_dashboards" ("tenant_id", "visibility", "name");
create index "report_dashboards_owner_idx" on "app_private"."report_dashboards" ("owner_id") where "owner_id" is not null;
alter table "app_private"."report_dashboards" enable row level security;
revoke all on "app_private"."report_dashboards" from public, anon, authenticated;
grant select on "app_private"."report_dashboards" to authenticated;
grant all on "app_private"."report_dashboards" to service_role;
create policy bsb_report_dashboards_read on "app_private"."report_dashboards"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

create table "app_private"."report_panels" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "dashboard_id" uuid not null references "app_private"."report_dashboards" ("id") on delete cascade,
  "position" integer not null constraint bsb_report_panels_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_report_panels_kind_check check ("kind" in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie')),
  "title" text not null default '' constraint bsb_report_panels_title_check check (length("title") <= 200),
  "report_id" uuid references "app_private"."reports" ("id") on delete cascade,
  "definition" jsonb constraint bsb_report_panels_definition_check check ("definition" is null or jsonb_typeof("definition") = 'object'),
  "options" jsonb not null default '{}'::jsonb constraint bsb_report_panels_options_check check (jsonb_typeof("options") = 'object'),
  "width" integer not null default 6 constraint bsb_report_panels_width_check check ("width" >= 1 and "width" <= 12),
  constraint bsb_report_panels_check check (("report_id" is not null) <> ("definition" is not null)),
  unique ("dashboard_id", "position")
);
create index "report_panels_report_idx" on "app_private"."report_panels" ("report_id") where "report_id" is not null;
alter table "app_private"."report_panels" enable row level security;
revoke all on "app_private"."report_panels" from public, anon, authenticated;
grant select on "app_private"."report_panels" to authenticated;
grant all on "app_private"."report_panels" to service_role;
create policy bsb_report_panels_read on "app_private"."report_panels"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and exists (select 1 from "app_private"."report_dashboards" z where z."id" = "dashboard_id"));

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
create table "app_private"."report_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "report_id" uuid references "app_private"."reports" ("id") on delete set null,
  "definition" jsonb not null constraint bsb_report_exports_definition_check check (jsonb_typeof("definition") = 'object'),
  "extra_filter" jsonb,
  "format" text not null constraint bsb_report_exports_format_check check ("format" in ('csv', 'json')),
  "status" text not null default 'queued' constraint bsb_report_exports_status_check check ("status" in ('queued', 'running', 'done', 'failed')),
  "requested_by" uuid references auth.users (id) on delete set null,
  "row_count" integer,
  "file_path" text,
  "error" text constraint bsb_report_exports_error_check check ("error" is null or length("error") <= 2000),
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "report_exports_tenant_idx" on "app_private"."report_exports" ("tenant_id", "created_at" desc);
create index "report_exports_requester_idx" on "app_private"."report_exports" ("requested_by") where "requested_by" is not null;
create index "report_exports_report_idx" on "app_private"."report_exports" ("report_id") where "report_id" is not null;
alter table "app_private"."report_exports" enable row level security;
revoke all on "app_private"."report_exports" from public, anon, authenticated;
grant select on "app_private"."report_exports" to authenticated;
grant all on "app_private"."report_exports" to service_role;
create policy bsb_report_exports_read on "app_private"."report_exports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and "requested_by" = (select auth.uid()));


-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function "app_private"."report_literal"(p_type text, p_value jsonb)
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
    raise exception 'a filter value must be a string, number or boolean' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a date filter value must be yyyy-mm-dd or a token such as today-7d' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'a number filter value must be a number' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      raise exception 'a boolean filter value must be true or false' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
revoke execute on function "app_private"."report_literal"(text, jsonb) from public, anon;
grant execute on function "app_private"."report_literal"(text, jsonb) to authenticated, service_role;

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function "app_private"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := '{"text":["contains","not_contains","starts_with","ends_with","is","is_not","empty","not_empty","is_any_of","is_none_of"],"number":["eq","neq","gt","gte","lt","lte","between","not_between","empty","not_empty"],"boolean":["is","is_not","empty","not_empty"],"date":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"],"timestamp":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"]}'::jsonb;
  v_arity constant jsonb := '{"contains":"one","not_contains":"one","starts_with":"one","ends_with":"one","is":"one","is_not":"one","empty":"none","not_empty":"none","eq":"one","neq":"one","gt":"one","gte":"one","lt":"one","lte":"one","between":"range","not_between":"range","is_before":"one","is_after":"one","is_on_or_before":"one","is_on_or_after":"one","is_any_of":"many","is_none_of":"many"}'::jsonb;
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
  if p_depth > 6 then
    raise exception 'a filter nests at most 6 groups deep' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    raise exception 'a filter node must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'a filter group needs a combinator of and or or, and a list of rules' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || "app_private"."report_filter_sql"(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    raise exception 'a filter rule needs a path of one column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    raise exception 'a filter names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    raise exception 'this operator does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := "app_private"."report_literal"(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      raise exception 'this operator needs a list of 1 to 100 values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    select string_agg("app_private"."report_literal"(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      raise exception 'this operator needs two values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_lit := "app_private"."report_literal"(v_ctype, v_val -> 0);
    v_lit2 := "app_private"."report_literal"(v_ctype, v_val -> 1);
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
    raise exception 'this operator is not supported' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
revoke execute on function "app_private"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "app_private"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function "app_private"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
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
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "app_private"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "app_private"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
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
revoke execute on function "app_private"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "app_private"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function "app_private"."check_report_definition"(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform "app_private"."compile_report"(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
revoke execute on function "app_private"."check_report_definition"(jsonb) from public, anon;
grant execute on function "app_private"."check_report_definition"(jsonb) to authenticated, service_role;

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function "app_private"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "app_private"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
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
revoke execute on function "app_private"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;
create or replace function "app_private"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row "app_private"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.write'), false)) then
    raise exception 'saving a report needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a report with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    raise exception 'a report needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  perform "app_private"."compile_report"(save_report.definition, save_report.tenant::text, null);
  if v_id is not null then
    select * into v_row from "app_private"."reports" where "id" = v_id and "tenant_id" = save_report.tenant for update;
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row."updated_at" is distinct from save_report.expected_version then
      raise exception 'the report changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "app_private"."reports" set "name" = save_report.name, "description" = save_report.description,
      "entity" = save_report.definition ->> 'entity', "definition" = save_report.definition,
      "visibility" = save_report.visibility, "updated_at" = now()
    where "id" = v_id;
  else
    insert into "app_private"."reports" ("tenant_id", "name", "description", "entity", "definition", "visibility", "owner_id")
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "app_private"."reports" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'entity', v_row."entity", 'definition', v_row."definition", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "app_private"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "app_private"."delete_report"(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."reports" where "id" = delete_report.report_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "app_private"."reports" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_report"(uuid) from public, anon;
grant execute on function "app_private"."delete_report"(uuid) to authenticated, service_role;

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function "app_private"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "app_private"."reports" x where x."id" = get_report.report_id
$$;
revoke execute on function "app_private"."get_report"(uuid) from public, anon;
grant execute on function "app_private"."get_report"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "app_private"."reports" x
  where x."tenant_id" = list_reports.tenant and (list_reports.entity is null or x."entity" = list_reports.entity)
$$;
revoke execute on function "app_private"."list_reports"(uuid, text) from public, anon;
grant execute on function "app_private"."list_reports"(uuid, text) to authenticated, service_role;

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function "app_private"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."reports";
begin
  select * into v_row from "app_private"."reports" x where x."id" = run_saved_report.report_id;
  if not found then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  return "app_private"."run_report"(v_row."tenant_id", v_row."definition", run_saved_report.extra_filter);
end;
$$;
revoke execute on function "app_private"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function "app_private"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row "app_private"."report_dashboards";
  v_panel jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.write'), false)) then
    raise exception 'saving a dashboard needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a dashboard with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    raise exception 'a dashboard needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    raise exception 'panels must be a list of at most 50 panels' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie') then
      raise exception 'a panel needs a kind of number, table, pivot, bar, line, area, pie' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if (v_panel ->> 'reportId' is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      raise exception 'a panel names a saved report or holds a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if v_panel ->> 'reportId' is not null and not exists (
      select 1 from "app_private"."reports" z where z."id" = (v_panel ->> 'reportId')::uuid and z."tenant_id" = save_report_dashboard.tenant
        and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    ) then
      raise exception 'a panel names a report you cannot see' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      perform "app_private"."compile_report"(v_panel -> 'definition', save_report_dashboard.tenant::text, null);
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      raise exception 'a panel''s width is 1 to 12' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
  end loop;
  if v_id is not null then
    select * into v_row from "app_private"."report_dashboards" where "id" = v_id and "tenant_id" = save_report_dashboard.tenant for update;
    if not found then
      raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row."updated_at" is distinct from save_report_dashboard.expected_version then
      raise exception 'the dashboard changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "app_private"."report_dashboards" set "name" = save_report_dashboard.name, "description" = save_report_dashboard.description,
      "visibility" = save_report_dashboard.visibility, "updated_at" = now()
    where "id" = v_id;
    delete from "app_private"."report_panels" where "dashboard_id" = v_id;
  else
    insert into "app_private"."report_dashboards" ("tenant_id", "name", "description", "visibility", "owner_id")
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into "app_private"."report_panels" ("tenant_id", "dashboard_id", "position", "kind", "title", "report_id", "definition", "options", "width")
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> 'reportId')::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "app_private"."report_dashboards" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "app_private"."report_panels" y where y."dashboard_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "app_private"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "app_private"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."report_dashboards";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."report_dashboards" where "id" = delete_report_dashboard.dashboard_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "app_private"."report_dashboards" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "app_private"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "app_private"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "app_private"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) from "app_private"."report_dashboards" x where x."id" = get_report_dashboard.dashboard_id
$$;
revoke execute on function "app_private"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "app_private"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "app_private"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "app_private"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) order by lower(x."name"), x."id"), '[]'::jsonb)
  from "app_private"."report_dashboards" x where x."tenant_id" = list_report_dashboards.tenant
$$;
revoke execute on function "app_private"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "app_private"."list_report_dashboards"(uuid) to authenticated, service_role;

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function "app_private"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash "app_private"."report_dashboards";
  v_panel "app_private"."report_panels";
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  select * into v_dash from "app_private"."report_dashboards" x where x."id" = run_report_dashboard.dashboard_id;
  if not found then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  for v_panel in select * from "app_private"."report_panels" y where y."dashboard_id" = v_dash."id" order by y."position" loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel."definition", (select z."definition" from "app_private"."reports" z where z."id" = v_panel."report_id"));
      if v_def is null then
        raise exception 'the panel''s report is gone or hidden from you' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
      end if;
      v_result := "app_private"."run_report"(v_dash."tenant_id", v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_panel."id", 'position', v_panel."position", 'kind', v_panel."kind", 'title', v_panel."title", 'reportId', v_panel."report_id", 'definition', v_panel."definition", 'options', v_panel."options", 'width', v_panel."width") || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', jsonb_build_object('id', v_dash."id", 'organizationId', v_dash."tenant_id", 'name', v_dash."name", 'description', v_dash."description", 'visibility', v_dash."visibility", 'ownerId', v_dash."owner_id", 'createdAt', v_dash."created_at", 'updatedAt', v_dash."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "app_private"."report_panels" y where y."dashboard_id" = v_dash."id"), '[]'::jsonb)) - 'panels', 'panels', v_out);
end;
$$;
revoke execute on function "app_private"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function "app_private"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row "app_private"."report_exports";
  v_report "app_private"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_report_export.tenant, 'reports.export'), false)) then
    raise exception 'exporting a report needs the reports.export permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if request_report_export.format is null or request_report_export.format not in ('csv', 'json') then
    raise exception 'format must be csv or json' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    raise exception 'export a saved report or a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if request_report_export.report_id is not null then
    select * into v_report from "app_private"."reports" z where z."id" = request_report_export.report_id and z."tenant_id" = request_report_export.tenant
      and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'));
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    v_def := v_report."definition";
  end if;
  perform "app_private"."compile_report"(v_def, request_report_export.tenant::text, null);
  insert into "app_private"."report_exports" ("tenant_id", "report_id", "definition", "extra_filter", "format", "requested_by")
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  null;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "app_private"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "app_private"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'reportId', x."report_id", 'format', x."format", 'status', x."status", 'requestedBy', x."requested_by", 'rowCount', x."row_count", 'filePath', x."file_path", 'error', x."error", 'createdAt', x."created_at", 'finishedAt', x."finished_at") from "app_private"."report_exports" x where x."id" = get_report_export.export_id
$$;
revoke execute on function "app_private"."get_report_export"(uuid) from public, anon;
grant execute on function "app_private"."get_report_export"(uuid) to authenticated, service_role;

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function "app_private"."run_report_export"(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."report_exports";
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  select * into v_row from "app_private"."report_exports" x where x."id" = run_report_export.export_id for update;
  if not found then
    raise exception 'no such export' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if v_row."status" not in ('queued', 'running') then
    return jsonb_build_object('id', v_row."id", 'status', v_row."status");
  end if;
  update "app_private"."report_exports" set "status" = 'running' where "id" = v_row."id";
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row."requested_by", 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := "app_private"."run_report"(v_row."tenant_id", v_row."definition" || jsonb_build_object('limit', 5000), v_row."extra_filter");
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return "app_private"."fail_report_export"(v_row."id", coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z."name" into v_name from "app_private"."reports" z where z."id" = v_row."report_id";
  return jsonb_build_object('id', v_row."id", 'format', v_row."format", 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
revoke execute on function "app_private"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."run_report_export"(uuid) to service_role;

create or replace function "app_private"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."report_exports";
begin
  update "app_private"."report_exports" x set "status" = 'done', "file_path" = complete_report_export.file_path,
    "row_count" = complete_report_export.row_count, "finished_at" = now(), "error" = null
  where x."id" = complete_report_export.export_id and x."status" = 'running'
  returning * into v_row;
  if not found then
    raise exception 'no running export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "app_private"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "app_private"."fail_report_export"(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."report_exports";
begin
  update "app_private"."report_exports" x set "status" = 'failed', "error" = left(coalesce(fail_report_export.message, 'failed'), 2000), "finished_at" = now()
  where x."id" = fail_report_export.export_id and x."status" in ('queued', 'running')
  returning * into v_row;
  if not found then
    raise exception 'no open export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "app_private"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "app_private"."fail_report_export"(uuid, text) to service_role;

-- The declared entities and their columns, for pickers.
create or replace function "app_private"."report_entities"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "app_private"."report_entities"() from public, anon;
grant execute on function "app_private"."report_entities"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."reports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."reports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."reports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."reports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."report_dashboards" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."report_dashboards" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."report_dashboards" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."report_dashboards" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."report_panels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."report_panels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."report_panels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."report_panels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."report_exports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."report_exports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."report_exports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."report_exports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "report_panels_tenant_idx" on "app_private"."report_panels" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."reports"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."report_dashboards"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What reports declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_reports"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_reports"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_reports"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block-data reports
-- @bsb-hash sha256:313f8ff81c6572274c0ecb427137a61a7e8c2f0cd9f7bc4103d0517148bb4e7b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block reports@1 managed
-- @bsb-hash sha256:da1bf0e373249d0c5b7a7f67eeef67e50de52b562be08486198adc48400eda3c
-- Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
create table "better_supabase"."reports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_reports_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_reports_description_check check ("description" is null or length("description") <= 2000),
  "entity" text not null,
  "definition" jsonb not null constraint bsb_reports_definition_check check (jsonb_typeof("definition") = 'object' and pg_column_size("definition") <= 65536),
  "visibility" text not null default 'private' constraint bsb_reports_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "reports_tenant_idx" on "better_supabase"."reports" ("tenant_id", "visibility", "name");
create index "reports_owner_idx" on "better_supabase"."reports" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."reports" enable row level security;
revoke all on "better_supabase"."reports" from public, anon, authenticated;
grant select on "better_supabase"."reports" to authenticated;
grant all on "better_supabase"."reports" to service_role;
create policy bsb_reports_read on "better_supabase"."reports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
create table "better_supabase"."report_dashboards" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_report_dashboards_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_report_dashboards_description_check check ("description" is null or length("description") <= 2000),
  "visibility" text not null default 'private' constraint bsb_report_dashboards_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "report_dashboards_tenant_idx" on "better_supabase"."report_dashboards" ("tenant_id", "visibility", "name");
create index "report_dashboards_owner_idx" on "better_supabase"."report_dashboards" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."report_dashboards" enable row level security;
revoke all on "better_supabase"."report_dashboards" from public, anon, authenticated;
grant select on "better_supabase"."report_dashboards" to authenticated;
grant all on "better_supabase"."report_dashboards" to service_role;
create policy bsb_report_dashboards_read on "better_supabase"."report_dashboards"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

create table "better_supabase"."report_panels" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "dashboard_id" uuid not null references "better_supabase"."report_dashboards" ("id") on delete cascade,
  "position" integer not null constraint bsb_report_panels_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_report_panels_kind_check check ("kind" in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie')),
  "title" text not null default '' constraint bsb_report_panels_title_check check (length("title") <= 200),
  "report_id" uuid references "better_supabase"."reports" ("id") on delete cascade,
  "definition" jsonb constraint bsb_report_panels_definition_check check ("definition" is null or jsonb_typeof("definition") = 'object'),
  "options" jsonb not null default '{}'::jsonb constraint bsb_report_panels_options_check check (jsonb_typeof("options") = 'object'),
  "width" integer not null default 6 constraint bsb_report_panels_width_check check ("width" >= 1 and "width" <= 12),
  constraint bsb_report_panels_check check (("report_id" is not null) <> ("definition" is not null)),
  unique ("dashboard_id", "position")
);
create index "report_panels_report_idx" on "better_supabase"."report_panels" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_panels" enable row level security;
revoke all on "better_supabase"."report_panels" from public, anon, authenticated;
grant select on "better_supabase"."report_panels" to authenticated;
grant all on "better_supabase"."report_panels" to service_role;
create policy bsb_report_panels_read on "better_supabase"."report_panels"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and exists (select 1 from "better_supabase"."report_dashboards" z where z."id" = "dashboard_id"));

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
create table "better_supabase"."report_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "report_id" uuid references "better_supabase"."reports" ("id") on delete set null,
  "definition" jsonb not null constraint bsb_report_exports_definition_check check (jsonb_typeof("definition") = 'object'),
  "extra_filter" jsonb,
  "format" text not null constraint bsb_report_exports_format_check check ("format" in ('csv', 'json')),
  "status" text not null default 'queued' constraint bsb_report_exports_status_check check ("status" in ('queued', 'running', 'done', 'failed')),
  "requested_by" uuid references auth.users (id) on delete set null,
  "row_count" integer,
  "file_path" text,
  "error" text constraint bsb_report_exports_error_check check ("error" is null or length("error") <= 2000),
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "report_exports_tenant_idx" on "better_supabase"."report_exports" ("tenant_id", "created_at" desc);
create index "report_exports_requester_idx" on "better_supabase"."report_exports" ("requested_by") where "requested_by" is not null;
create index "report_exports_report_idx" on "better_supabase"."report_exports" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_exports" enable row level security;
revoke all on "better_supabase"."report_exports" from public, anon, authenticated;
grant select on "better_supabase"."report_exports" to authenticated;
grant all on "better_supabase"."report_exports" to service_role;
create policy bsb_report_exports_read on "better_supabase"."report_exports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and "requested_by" = (select auth.uid()));


-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function "better_supabase"."report_literal"(p_type text, p_value jsonb)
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
    raise exception 'a filter value must be a string, number or boolean' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a date filter value must be yyyy-mm-dd or a token such as today-7d' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'a number filter value must be a number' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      raise exception 'a boolean filter value must be true or false' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
revoke execute on function "better_supabase"."report_literal"(text, jsonb) from public, anon;
grant execute on function "better_supabase"."report_literal"(text, jsonb) to authenticated, service_role;

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function "better_supabase"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := '{"text":["contains","not_contains","starts_with","ends_with","is","is_not","empty","not_empty","is_any_of","is_none_of"],"number":["eq","neq","gt","gte","lt","lte","between","not_between","empty","not_empty"],"boolean":["is","is_not","empty","not_empty"],"date":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"],"timestamp":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"]}'::jsonb;
  v_arity constant jsonb := '{"contains":"one","not_contains":"one","starts_with":"one","ends_with":"one","is":"one","is_not":"one","empty":"none","not_empty":"none","eq":"one","neq":"one","gt":"one","gte":"one","lt":"one","lte":"one","between":"range","not_between":"range","is_before":"one","is_after":"one","is_on_or_before":"one","is_on_or_after":"one","is_any_of":"many","is_none_of":"many"}'::jsonb;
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
  if p_depth > 6 then
    raise exception 'a filter nests at most 6 groups deep' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    raise exception 'a filter node must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'a filter group needs a combinator of and or or, and a list of rules' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || "better_supabase"."report_filter_sql"(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    raise exception 'a filter rule needs a path of one column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    raise exception 'a filter names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    raise exception 'this operator does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      raise exception 'this operator needs a list of 1 to 100 values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    select string_agg("better_supabase"."report_literal"(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      raise exception 'this operator needs two values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val -> 0);
    v_lit2 := "better_supabase"."report_literal"(v_ctype, v_val -> 1);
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
    raise exception 'this operator is not supported' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
revoke execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function "better_supabase"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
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
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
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
revoke execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function "better_supabase"."check_report_definition"(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform "better_supabase"."compile_report"(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
revoke execute on function "better_supabase"."check_report_definition"(jsonb) from public, anon;
grant execute on function "better_supabase"."check_report_definition"(jsonb) to authenticated, service_role;

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function "better_supabase"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "better_supabase"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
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
revoke execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.write'), false)) then
    raise exception 'saving a report needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a report with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    raise exception 'a report needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  perform "better_supabase"."compile_report"(save_report.definition, save_report.tenant::text, null);
  if v_id is not null then
    select * into v_row from "better_supabase"."reports" where "id" = v_id and "tenant_id" = save_report.tenant for update;
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row."updated_at" is distinct from save_report.expected_version then
      raise exception 'the report changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."reports" set "name" = save_report.name, "description" = save_report.description,
      "entity" = save_report.definition ->> 'entity', "definition" = save_report.definition,
      "visibility" = save_report.visibility, "updated_at" = now()
    where "id" = v_id;
  else
    insert into "better_supabase"."reports" ("tenant_id", "name", "description", "entity", "definition", "visibility", "owner_id")
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'entity', v_row."entity", 'definition', v_row."definition", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report"(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = delete_report.report_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."reports" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report"(uuid) to authenticated, service_role;

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function "better_supabase"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."reports" x where x."id" = get_report.report_id
$$;
revoke execute on function "better_supabase"."get_report"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."reports" x
  where x."tenant_id" = list_reports.tenant and (list_reports.entity is null or x."entity" = list_reports.entity)
$$;
revoke execute on function "better_supabase"."list_reports"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_reports"(uuid, text) to authenticated, service_role;

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function "better_supabase"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  select * into v_row from "better_supabase"."reports" x where x."id" = run_saved_report.report_id;
  if not found then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  return "better_supabase"."run_report"(v_row."tenant_id", v_row."definition", run_saved_report.extra_filter);
end;
$$;
revoke execute on function "better_supabase"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function "better_supabase"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row "better_supabase"."report_dashboards";
  v_panel jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.write'), false)) then
    raise exception 'saving a dashboard needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a dashboard with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    raise exception 'a dashboard needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    raise exception 'panels must be a list of at most 50 panels' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie') then
      raise exception 'a panel needs a kind of number, table, pivot, bar, line, area, pie' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if (v_panel ->> 'reportId' is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      raise exception 'a panel names a saved report or holds a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if v_panel ->> 'reportId' is not null and not exists (
      select 1 from "better_supabase"."reports" z where z."id" = (v_panel ->> 'reportId')::uuid and z."tenant_id" = save_report_dashboard.tenant
        and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    ) then
      raise exception 'a panel names a report you cannot see' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      perform "better_supabase"."compile_report"(v_panel -> 'definition', save_report_dashboard.tenant::text, null);
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      raise exception 'a panel''s width is 1 to 12' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
  end loop;
  if v_id is not null then
    select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id and "tenant_id" = save_report_dashboard.tenant for update;
    if not found then
      raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row."updated_at" is distinct from save_report_dashboard.expected_version then
      raise exception 'the dashboard changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."report_dashboards" set "name" = save_report_dashboard.name, "description" = save_report_dashboard.description,
      "visibility" = save_report_dashboard.visibility, "updated_at" = now()
    where "id" = v_id;
    delete from "better_supabase"."report_panels" where "dashboard_id" = v_id;
  else
    insert into "better_supabase"."report_dashboards" ("tenant_id", "name", "description", "visibility", "owner_id")
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into "better_supabase"."report_panels" ("tenant_id", "dashboard_id", "position", "kind", "title", "report_id", "definition", "options", "width")
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> 'reportId')::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_dashboards";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = delete_report_dashboard.dashboard_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."report_dashboards" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) from "better_supabase"."report_dashboards" x where x."id" = get_report_dashboard.dashboard_id
$$;
revoke execute on function "better_supabase"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."report_dashboards" x where x."tenant_id" = list_report_dashboards.tenant
$$;
revoke execute on function "better_supabase"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "better_supabase"."list_report_dashboards"(uuid) to authenticated, service_role;

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function "better_supabase"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash "better_supabase"."report_dashboards";
  v_panel "better_supabase"."report_panels";
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  select * into v_dash from "better_supabase"."report_dashboards" x where x."id" = run_report_dashboard.dashboard_id;
  if not found then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  for v_panel in select * from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id" order by y."position" loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel."definition", (select z."definition" from "better_supabase"."reports" z where z."id" = v_panel."report_id"));
      if v_def is null then
        raise exception 'the panel''s report is gone or hidden from you' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
      end if;
      v_result := "better_supabase"."run_report"(v_dash."tenant_id", v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_panel."id", 'position', v_panel."position", 'kind', v_panel."kind", 'title', v_panel."title", 'reportId', v_panel."report_id", 'definition', v_panel."definition", 'options', v_panel."options", 'width', v_panel."width") || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', jsonb_build_object('id', v_dash."id", 'organizationId', v_dash."tenant_id", 'name', v_dash."name", 'description', v_dash."description", 'visibility', v_dash."visibility", 'ownerId', v_dash."owner_id", 'createdAt', v_dash."created_at", 'updatedAt', v_dash."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id"), '[]'::jsonb)) - 'panels', 'panels', v_out);
end;
$$;
revoke execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function "better_supabase"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row "better_supabase"."report_exports";
  v_report "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_report_export.tenant, 'reports.export'), false)) then
    raise exception 'exporting a report needs the reports.export permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if request_report_export.format is null or request_report_export.format not in ('csv', 'json') then
    raise exception 'format must be csv or json' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    raise exception 'export a saved report or a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if request_report_export.report_id is not null then
    select * into v_report from "better_supabase"."reports" z where z."id" = request_report_export.report_id and z."tenant_id" = request_report_export.tenant
      and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'));
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    v_def := v_report."definition";
  end if;
  perform "better_supabase"."compile_report"(v_def, request_report_export.tenant::text, null);
  insert into "better_supabase"."report_exports" ("tenant_id", "report_id", "definition", "extra_filter", "format", "requested_by")
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  null;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'reportId', x."report_id", 'format', x."format", 'status', x."status", 'requestedBy', x."requested_by", 'rowCount', x."row_count", 'filePath', x."file_path", 'error', x."error", 'createdAt', x."created_at", 'finishedAt', x."finished_at") from "better_supabase"."report_exports" x where x."id" = get_report_export.export_id
$$;
revoke execute on function "better_supabase"."get_report_export"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_export"(uuid) to authenticated, service_role;

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function "better_supabase"."run_report_export"(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  select * into v_row from "better_supabase"."report_exports" x where x."id" = run_report_export.export_id for update;
  if not found then
    raise exception 'no such export' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if v_row."status" not in ('queued', 'running') then
    return jsonb_build_object('id', v_row."id", 'status', v_row."status");
  end if;
  update "better_supabase"."report_exports" set "status" = 'running' where "id" = v_row."id";
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row."requested_by", 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := "better_supabase"."run_report"(v_row."tenant_id", v_row."definition" || jsonb_build_object('limit', 5000), v_row."extra_filter");
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return "better_supabase"."fail_report_export"(v_row."id", coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z."name" into v_name from "better_supabase"."reports" z where z."id" = v_row."report_id";
  return jsonb_build_object('id', v_row."id", 'format', v_row."format", 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."run_report_export"(uuid) to service_role;

create or replace function "better_supabase"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'done', "file_path" = complete_report_export.file_path,
    "row_count" = complete_report_export.row_count, "finished_at" = now(), "error" = null
  where x."id" = complete_report_export.export_id and x."status" = 'running'
  returning * into v_row;
  if not found then
    raise exception 'no running export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "better_supabase"."fail_report_export"(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'failed', "error" = left(coalesce(fail_report_export.message, 'failed'), 2000), "finished_at" = now()
  where x."id" = fail_report_export.export_id and x."status" in ('queued', 'running')
  returning * into v_row;
  if not found then
    raise exception 'no open export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_report_export"(uuid, text) to service_role;

-- The declared entities and their columns, for pickers.
create or replace function "better_supabase"."report_entities"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."report_entities"() from public, anon;
grant execute on function "better_supabase"."report_entities"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."reports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."reports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."reports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."reports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_dashboards" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_dashboards" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_dashboards" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_dashboards" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_panels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_panels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_panels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_panels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_exports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_exports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_exports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_exports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "report_panels_tenant_idx" on "better_supabase"."report_panels" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."reports"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."report_dashboards"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What reports declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_reports"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_reports"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_reports"() to service_role;

-- blocks.reports.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."report_literal"(p_type text, p_value jsonb)
returns text
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."report_literal"($1, $2) $$;
revoke execute on function "api"."report_literal"(text, jsonb) from public, anon;
grant execute on function "api"."report_literal"(text, jsonb) to authenticated, service_role;

create or replace function "api"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."report_filter_sql"($1, $2, $3) $$;
revoke execute on function "api"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "api"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

create or replace function "api"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."compile_report"($1, $2, $3) $$;
revoke execute on function "api"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "api"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

create or replace function "api"."check_report_definition"(definition jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."check_report_definition"($1) $$;
revoke execute on function "api"."check_report_definition"(jsonb) from public, anon;
grant execute on function "api"."check_report_definition"(jsonb) to authenticated, service_role;

create or replace function "api"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_report"($1, $2, $3) $$;
revoke execute on function "api"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_report"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "api"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."delete_report"(report_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_report"($1) $$;
revoke execute on function "api"."delete_report"(uuid) from public, anon;
grant execute on function "api"."delete_report"(uuid) to authenticated, service_role;

create or replace function "api"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_report"($1) $$;
revoke execute on function "api"."get_report"(uuid) from public, anon;
grant execute on function "api"."get_report"(uuid) to authenticated, service_role;

create or replace function "api"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_reports"($1, $2) $$;
revoke execute on function "api"."list_reports"(uuid, text) from public, anon;
grant execute on function "api"."list_reports"(uuid, text) to authenticated, service_role;

create or replace function "api"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_saved_report"($1, $2) $$;
revoke execute on function "api"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "api"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_report_dashboard"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "api"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_report_dashboard"($1) $$;
revoke execute on function "api"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "api"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "api"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_report_dashboard"($1) $$;
revoke execute on function "api"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "api"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "api"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_report_dashboards"($1) $$;
revoke execute on function "api"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "api"."list_report_dashboards"(uuid) to authenticated, service_role;

create or replace function "api"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_report_dashboard"($1, $2) $$;
revoke execute on function "api"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "api"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."request_report_export"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_report_export"($1) $$;
revoke execute on function "api"."get_report_export"(uuid) from public, anon;
grant execute on function "api"."get_report_export"(uuid) to authenticated, service_role;

create or replace function "api"."run_report_export"(export_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_report_export"($1) $$;
revoke execute on function "api"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "api"."run_report_export"(uuid) to service_role;

create or replace function "api"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_report_export"($1, $2, $3) $$;
revoke execute on function "api"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "api"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "api"."fail_report_export"(export_id uuid, message text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_report_export"($1, $2) $$;
revoke execute on function "api"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."fail_report_export"(uuid, text) to service_role;

create or replace function "api"."report_entities"()
returns jsonb
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."report_entities"() $$;
revoke execute on function "api"."report_entities"() from public, anon;
grant execute on function "api"."report_entities"() to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block-data reports
-- @bsb-hash sha256:313f8ff81c6572274c0ecb427137a61a7e8c2f0cd9f7bc4103d0517148bb4e7b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block reports@1 managed
-- @bsb-hash sha256:66bf700a8d11b2a8e90d00d4279d4c772c51eefcce771c935b5730d57a86956a
-- Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
-- better_supabase.reports is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."reports" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."reports" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."reports" add column if not exists "name" text constraint bsb_reports_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."reports" add column if not exists "description" text constraint bsb_reports_description_check check ("description" is null or length("description") <= 2000);
alter table "better_supabase"."reports" add column if not exists "entity" text;
alter table "better_supabase"."reports" add column if not exists "definition" jsonb constraint bsb_reports_definition_check check (jsonb_typeof("definition") = 'object' and pg_column_size("definition") <= 65536);
alter table "better_supabase"."reports" add column if not exists "visibility" text not null default 'private' constraint bsb_reports_visibility_check check ("visibility" in ('private', 'tenant'));
alter table "better_supabase"."reports" add column if not exists "owner_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."reports" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."reports" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "reports_id_idx" on "better_supabase"."reports" ("id");
create index if not exists "reports_tenant_idx" on "better_supabase"."reports" ("tenant_id", "visibility", "name");
create index if not exists "reports_owner_idx" on "better_supabase"."reports" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."reports" enable row level security;
grant select on "better_supabase"."reports" to authenticated;
grant all on "better_supabase"."reports" to service_role;
create policy bsb_reports_select on "better_supabase"."reports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
-- better_supabase.report_dashboards is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."report_dashboards" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."report_dashboards" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."report_dashboards" add column if not exists "name" text constraint bsb_report_dashboards_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."report_dashboards" add column if not exists "description" text constraint bsb_report_dashboards_description_check check ("description" is null or length("description") <= 2000);
alter table "better_supabase"."report_dashboards" add column if not exists "visibility" text not null default 'private' constraint bsb_report_dashboards_visibility_check check ("visibility" in ('private', 'tenant'));
alter table "better_supabase"."report_dashboards" add column if not exists "owner_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."report_dashboards" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."report_dashboards" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "report_dashboards_id_idx" on "better_supabase"."report_dashboards" ("id");
create index if not exists "report_dashboards_tenant_idx" on "better_supabase"."report_dashboards" ("tenant_id", "visibility", "name");
create index if not exists "report_dashboards_owner_idx" on "better_supabase"."report_dashboards" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."report_dashboards" enable row level security;
grant select on "better_supabase"."report_dashboards" to authenticated;
grant all on "better_supabase"."report_dashboards" to service_role;
create policy bsb_report_dashboards_select on "better_supabase"."report_dashboards"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- better_supabase.report_panels is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."report_panels" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."report_panels" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."report_panels" add column if not exists "dashboard_id" uuid references "better_supabase"."report_dashboards" ("id") on delete cascade;
alter table "better_supabase"."report_panels" add column if not exists "position" integer constraint bsb_report_panels_position_check check ("position" >= 0);
alter table "better_supabase"."report_panels" add column if not exists "kind" text constraint bsb_report_panels_kind_check check ("kind" in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie'));
alter table "better_supabase"."report_panels" add column if not exists "title" text not null default '' constraint bsb_report_panels_title_check check (length("title") <= 200);
alter table "better_supabase"."report_panels" add column if not exists "report_id" uuid references "better_supabase"."reports" ("id") on delete cascade;
alter table "better_supabase"."report_panels" add column if not exists "definition" jsonb constraint bsb_report_panels_definition_check check ("definition" is null or jsonb_typeof("definition") = 'object');
alter table "better_supabase"."report_panels" add column if not exists "options" jsonb not null default '{}'::jsonb constraint bsb_report_panels_options_check check (jsonb_typeof("options") = 'object');
alter table "better_supabase"."report_panels" add column if not exists "width" integer not null default 6 constraint bsb_report_panels_width_check check ("width" >= 1 and "width" <= 12);
create index if not exists "report_panels_id_idx" on "better_supabase"."report_panels" ("id");
create index if not exists "report_panels_dashboard_id_idx" on "better_supabase"."report_panels" ("dashboard_id");
create index if not exists "report_panels_report_idx" on "better_supabase"."report_panels" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_panels" enable row level security;
grant select on "better_supabase"."report_panels" to authenticated;
grant all on "better_supabase"."report_panels" to service_role;
create policy bsb_report_panels_select on "better_supabase"."report_panels"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and exists (select 1 from "better_supabase"."report_dashboards" z where z."id" = "dashboard_id"));

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
-- better_supabase.report_exports is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."report_exports" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."report_exports" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."report_exports" add column if not exists "report_id" uuid references "better_supabase"."reports" ("id") on delete set null;
alter table "better_supabase"."report_exports" add column if not exists "definition" jsonb constraint bsb_report_exports_definition_check check (jsonb_typeof("definition") = 'object');
alter table "better_supabase"."report_exports" add column if not exists "extra_filter" jsonb;
alter table "better_supabase"."report_exports" add column if not exists "format" text constraint bsb_report_exports_format_check check ("format" in ('csv', 'json'));
alter table "better_supabase"."report_exports" add column if not exists "status" text not null default 'queued' constraint bsb_report_exports_status_check check ("status" in ('queued', 'running', 'done', 'failed'));
alter table "better_supabase"."report_exports" add column if not exists "requested_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."report_exports" add column if not exists "row_count" integer;
alter table "better_supabase"."report_exports" add column if not exists "file_path" text;
alter table "better_supabase"."report_exports" add column if not exists "error" text constraint bsb_report_exports_error_check check ("error" is null or length("error") <= 2000);
alter table "better_supabase"."report_exports" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."report_exports" add column if not exists "finished_at" timestamptz;
create index if not exists "report_exports_id_idx" on "better_supabase"."report_exports" ("id");
create index if not exists "report_exports_tenant_idx" on "better_supabase"."report_exports" ("tenant_id", "created_at" desc);
create index if not exists "report_exports_requester_idx" on "better_supabase"."report_exports" ("requested_by") where "requested_by" is not null;
create index if not exists "report_exports_report_idx" on "better_supabase"."report_exports" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_exports" enable row level security;
grant select on "better_supabase"."report_exports" to authenticated;
grant all on "better_supabase"."report_exports" to service_role;
create policy bsb_report_exports_select on "better_supabase"."report_exports"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and "requested_by" = (select auth.uid()));


-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function "better_supabase"."report_literal"(p_type text, p_value jsonb)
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
    raise exception 'a filter value must be a string, number or boolean' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a date filter value must be yyyy-mm-dd or a token such as today-7d' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'a number filter value must be a number' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      raise exception 'a boolean filter value must be true or false' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
revoke execute on function "better_supabase"."report_literal"(text, jsonb) from public, anon;
grant execute on function "better_supabase"."report_literal"(text, jsonb) to authenticated, service_role;

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function "better_supabase"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := '{"text":["contains","not_contains","starts_with","ends_with","is","is_not","empty","not_empty","is_any_of","is_none_of"],"number":["eq","neq","gt","gte","lt","lte","between","not_between","empty","not_empty"],"boolean":["is","is_not","empty","not_empty"],"date":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"],"timestamp":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"]}'::jsonb;
  v_arity constant jsonb := '{"contains":"one","not_contains":"one","starts_with":"one","ends_with":"one","is":"one","is_not":"one","empty":"none","not_empty":"none","eq":"one","neq":"one","gt":"one","gte":"one","lt":"one","lte":"one","between":"range","not_between":"range","is_before":"one","is_after":"one","is_on_or_before":"one","is_on_or_after":"one","is_any_of":"many","is_none_of":"many"}'::jsonb;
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
  if p_depth > 6 then
    raise exception 'a filter nests at most 6 groups deep' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    raise exception 'a filter node must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'a filter group needs a combinator of and or or, and a list of rules' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || "better_supabase"."report_filter_sql"(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    raise exception 'a filter rule needs a path of one column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    raise exception 'a filter names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    raise exception 'this operator does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      raise exception 'this operator needs a list of 1 to 100 values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    select string_agg("better_supabase"."report_literal"(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      raise exception 'this operator needs two values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val -> 0);
    v_lit2 := "better_supabase"."report_literal"(v_ctype, v_val -> 1);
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
    raise exception 'this operator is not supported' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
revoke execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function "better_supabase"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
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
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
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
revoke execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function "better_supabase"."check_report_definition"(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform "better_supabase"."compile_report"(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
revoke execute on function "better_supabase"."check_report_definition"(jsonb) from public, anon;
grant execute on function "better_supabase"."check_report_definition"(jsonb) to authenticated, service_role;

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function "better_supabase"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "better_supabase"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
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
revoke execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.write'), false)) then
    raise exception 'saving a report needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a report with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    raise exception 'a report needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  perform "better_supabase"."compile_report"(save_report.definition, save_report.tenant::text, null);
  if v_id is not null then
    select * into v_row from "better_supabase"."reports" where "id" = v_id and "tenant_id" = save_report.tenant for update;
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row."updated_at" is distinct from save_report.expected_version then
      raise exception 'the report changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."reports" set "name" = save_report.name, "description" = save_report.description,
      "entity" = save_report.definition ->> 'entity', "definition" = save_report.definition,
      "visibility" = save_report.visibility, "updated_at" = now()
    where "id" = v_id;
  else
    insert into "better_supabase"."reports" ("tenant_id", "name", "description", "entity", "definition", "visibility", "owner_id")
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'entity', v_row."entity", 'definition', v_row."definition", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report"(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = delete_report.report_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."reports" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report"(uuid) to authenticated, service_role;

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function "better_supabase"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."reports" x where x."id" = get_report.report_id
$$;
revoke execute on function "better_supabase"."get_report"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."reports" x
  where x."tenant_id" = list_reports.tenant and (list_reports.entity is null or x."entity" = list_reports.entity)
$$;
revoke execute on function "better_supabase"."list_reports"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_reports"(uuid, text) to authenticated, service_role;

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function "better_supabase"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  select * into v_row from "better_supabase"."reports" x where x."id" = run_saved_report.report_id;
  if not found then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  return "better_supabase"."run_report"(v_row."tenant_id", v_row."definition", run_saved_report.extra_filter);
end;
$$;
revoke execute on function "better_supabase"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function "better_supabase"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row "better_supabase"."report_dashboards";
  v_panel jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.write'), false)) then
    raise exception 'saving a dashboard needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a dashboard with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    raise exception 'a dashboard needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    raise exception 'panels must be a list of at most 50 panels' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie') then
      raise exception 'a panel needs a kind of number, table, pivot, bar, line, area, pie' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if (v_panel ->> 'reportId' is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      raise exception 'a panel names a saved report or holds a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if v_panel ->> 'reportId' is not null and not exists (
      select 1 from "better_supabase"."reports" z where z."id" = (v_panel ->> 'reportId')::uuid and z."tenant_id" = save_report_dashboard.tenant
        and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    ) then
      raise exception 'a panel names a report you cannot see' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      perform "better_supabase"."compile_report"(v_panel -> 'definition', save_report_dashboard.tenant::text, null);
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      raise exception 'a panel''s width is 1 to 12' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
  end loop;
  if v_id is not null then
    select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id and "tenant_id" = save_report_dashboard.tenant for update;
    if not found then
      raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row."updated_at" is distinct from save_report_dashboard.expected_version then
      raise exception 'the dashboard changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."report_dashboards" set "name" = save_report_dashboard.name, "description" = save_report_dashboard.description,
      "visibility" = save_report_dashboard.visibility, "updated_at" = now()
    where "id" = v_id;
    delete from "better_supabase"."report_panels" where "dashboard_id" = v_id;
  else
    insert into "better_supabase"."report_dashboards" ("tenant_id", "name", "description", "visibility", "owner_id")
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into "better_supabase"."report_panels" ("tenant_id", "dashboard_id", "position", "kind", "title", "report_id", "definition", "options", "width")
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> 'reportId')::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_dashboards";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = delete_report_dashboard.dashboard_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.read'), false)) then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."report_dashboards" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) from "better_supabase"."report_dashboards" x where x."id" = get_report_dashboard.dashboard_id
$$;
revoke execute on function "better_supabase"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."report_dashboards" x where x."tenant_id" = list_report_dashboards.tenant
$$;
revoke execute on function "better_supabase"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "better_supabase"."list_report_dashboards"(uuid) to authenticated, service_role;

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function "better_supabase"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash "better_supabase"."report_dashboards";
  v_panel "better_supabase"."report_panels";
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  select * into v_dash from "better_supabase"."report_dashboards" x where x."id" = run_report_dashboard.dashboard_id;
  if not found then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  for v_panel in select * from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id" order by y."position" loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel."definition", (select z."definition" from "better_supabase"."reports" z where z."id" = v_panel."report_id"));
      if v_def is null then
        raise exception 'the panel''s report is gone or hidden from you' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
      end if;
      v_result := "better_supabase"."run_report"(v_dash."tenant_id", v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_panel."id", 'position', v_panel."position", 'kind', v_panel."kind", 'title', v_panel."title", 'reportId', v_panel."report_id", 'definition', v_panel."definition", 'options', v_panel."options", 'width', v_panel."width") || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', jsonb_build_object('id', v_dash."id", 'organizationId', v_dash."tenant_id", 'name', v_dash."name", 'description', v_dash."description", 'visibility', v_dash."visibility", 'ownerId', v_dash."owner_id", 'createdAt', v_dash."created_at", 'updatedAt', v_dash."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id"), '[]'::jsonb)) - 'panels', 'panels', v_out);
end;
$$;
revoke execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function "better_supabase"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row "better_supabase"."report_exports";
  v_report "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_report_export.tenant, 'reports.export'), false)) then
    raise exception 'exporting a report needs the reports.export permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if request_report_export.format is null or request_report_export.format not in ('csv', 'json') then
    raise exception 'format must be csv or json' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    raise exception 'export a saved report or a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if request_report_export.report_id is not null then
    select * into v_report from "better_supabase"."reports" z where z."id" = request_report_export.report_id and z."tenant_id" = request_report_export.tenant
      and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'));
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    v_def := v_report."definition";
  end if;
  perform "better_supabase"."compile_report"(v_def, request_report_export.tenant::text, null);
  insert into "better_supabase"."report_exports" ("tenant_id", "report_id", "definition", "extra_filter", "format", "requested_by")
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  null;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'reportId', x."report_id", 'format', x."format", 'status', x."status", 'requestedBy', x."requested_by", 'rowCount', x."row_count", 'filePath', x."file_path", 'error', x."error", 'createdAt', x."created_at", 'finishedAt', x."finished_at") from "better_supabase"."report_exports" x where x."id" = get_report_export.export_id
$$;
revoke execute on function "better_supabase"."get_report_export"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_export"(uuid) to authenticated, service_role;

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function "better_supabase"."run_report_export"(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  select * into v_row from "better_supabase"."report_exports" x where x."id" = run_report_export.export_id for update;
  if not found then
    raise exception 'no such export' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if v_row."status" not in ('queued', 'running') then
    return jsonb_build_object('id', v_row."id", 'status', v_row."status");
  end if;
  update "better_supabase"."report_exports" set "status" = 'running' where "id" = v_row."id";
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row."requested_by", 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := "better_supabase"."run_report"(v_row."tenant_id", v_row."definition" || jsonb_build_object('limit', 5000), v_row."extra_filter");
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return "better_supabase"."fail_report_export"(v_row."id", coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z."name" into v_name from "better_supabase"."reports" z where z."id" = v_row."report_id";
  return jsonb_build_object('id', v_row."id", 'format', v_row."format", 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."run_report_export"(uuid) to service_role;

create or replace function "better_supabase"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'done', "file_path" = complete_report_export.file_path,
    "row_count" = complete_report_export.row_count, "finished_at" = now(), "error" = null
  where x."id" = complete_report_export.export_id and x."status" = 'running'
  returning * into v_row;
  if not found then
    raise exception 'no running export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "better_supabase"."fail_report_export"(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'failed', "error" = left(coalesce(fail_report_export.message, 'failed'), 2000), "finished_at" = now()
  where x."id" = fail_report_export.export_id and x."status" in ('queued', 'running')
  returning * into v_row;
  if not found then
    raise exception 'no open export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_report_export"(uuid, text) to service_role;

-- The declared entities and their columns, for pickers.
create or replace function "better_supabase"."report_entities"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."report_entities"() from public, anon;
grant execute on function "better_supabase"."report_entities"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."reports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."reports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."reports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."reports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_dashboards" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_dashboards" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_dashboards" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_dashboards" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_panels" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_panels" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_panels" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_panels" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_exports" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_exports" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_exports" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_exports" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "report_panels_tenant_idx" on "better_supabase"."report_panels" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."reports"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."report_dashboards"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What reports declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_reports"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_reports"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_reports"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block-data reports
-- @bsb-hash sha256:313f8ff81c6572274c0ecb427137a61a7e8c2f0cd9f7bc4103d0517148bb4e7b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block reports@1 managed
-- @bsb-hash sha256:d705d7f4c8b5a9c47d7276763cf6923d6d5a4342409c47c48cf7968a5721e02c
-- Report definitions as plain JSON over declared entities (filter tree, row and column groupings with date buckets, measures, sort, limit), compiled to SQL that runs with the caller's row level security, pivots, dashboards of number cards and charts, and exports through the queue that run as the requester.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Saved report definitions: plain JSON over an entity the app declared, shown
-- to their owner or, when shared, to the whole tenant.
create table "better_supabase"."reports" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_reports_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_reports_description_check check ("description" is null or length("description") <= 2000),
  "entity" text not null,
  "definition" jsonb not null constraint bsb_reports_definition_check check (jsonb_typeof("definition") = 'object' and pg_column_size("definition") <= 65536),
  "visibility" text not null default 'private' constraint bsb_reports_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "reports_tenant_idx" on "better_supabase"."reports" ("org_id", "visibility", "name");
create index "reports_owner_idx" on "better_supabase"."reports" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."reports" enable row level security;
revoke all on "better_supabase"."reports" from public, anon, authenticated;
grant select on "better_supabase"."reports" to authenticated;
grant all on "better_supabase"."reports" to service_role;
create policy bsb_reports_read on "better_supabase"."reports"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

-- A dashboard: a set of panels, each over a saved report or an inline
-- definition.
create table "better_supabase"."report_dashboards" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_report_dashboards_name_check check (length("name") >= 1 and length("name") <= 200),
  "description" text constraint bsb_report_dashboards_description_check check ("description" is null or length("description") <= 2000),
  "visibility" text not null default 'private' constraint bsb_report_dashboards_visibility_check check ("visibility" in ('private', 'tenant')),
  "owner_id" uuid references auth.users (id) on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create index "report_dashboards_tenant_idx" on "better_supabase"."report_dashboards" ("org_id", "visibility", "name");
create index "report_dashboards_owner_idx" on "better_supabase"."report_dashboards" ("owner_id") where "owner_id" is not null;
alter table "better_supabase"."report_dashboards" enable row level security;
revoke all on "better_supabase"."report_dashboards" from public, anon, authenticated;
grant select on "better_supabase"."report_dashboards" to authenticated;
grant all on "better_supabase"."report_dashboards" to service_role;
create policy bsb_report_dashboards_read on "better_supabase"."report_dashboards"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and ("visibility" = 'tenant' or "owner_id" = (select auth.uid())));

create table "better_supabase"."report_panels" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "dashboard_id" uuid not null references "better_supabase"."report_dashboards" ("id") on delete cascade,
  "position" integer not null constraint bsb_report_panels_position_check check ("position" >= 0),
  "kind" text not null constraint bsb_report_panels_kind_check check ("kind" in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie')),
  "title" text not null default '' constraint bsb_report_panels_title_check check (length("title") <= 200),
  "report_id" uuid references "better_supabase"."reports" ("id") on delete cascade,
  "definition" jsonb constraint bsb_report_panels_definition_check check ("definition" is null or jsonb_typeof("definition") = 'object'),
  "options" jsonb not null default '{}'::jsonb constraint bsb_report_panels_options_check check (jsonb_typeof("options") = 'object'),
  "width" integer not null default 6 constraint bsb_report_panels_width_check check ("width" >= 1 and "width" <= 12),
  constraint bsb_report_panels_check check (("report_id" is not null) <> ("definition" is not null)),
  unique ("dashboard_id", "position")
);
create index "report_panels_report_idx" on "better_supabase"."report_panels" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_panels" enable row level security;
revoke all on "better_supabase"."report_panels" from public, anon, authenticated;
grant select on "better_supabase"."report_panels" to authenticated;
grant all on "better_supabase"."report_panels" to service_role;
create policy bsb_report_panels_read on "better_supabase"."report_panels"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and exists (select 1 from "better_supabase"."report_dashboards" z where z."id" = "dashboard_id"));

-- A requested export. A job on the reports_export queue runs the report as
-- the requester and stores the file; file_path is an object path.
create table "better_supabase"."report_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "report_id" uuid references "better_supabase"."reports" ("id") on delete set null,
  "definition" jsonb not null constraint bsb_report_exports_definition_check check (jsonb_typeof("definition") = 'object'),
  "extra_filter" jsonb,
  "format" text not null constraint bsb_report_exports_format_check check ("format" in ('csv', 'json')),
  "status" text not null default 'queued' constraint bsb_report_exports_status_check check ("status" in ('queued', 'running', 'done', 'failed')),
  "requested_by" uuid references auth.users (id) on delete set null,
  "row_count" integer,
  "file_path" text,
  "error" text constraint bsb_report_exports_error_check check ("error" is null or length("error") <= 2000),
  "created_at" timestamptz not null default now(),
  "finished_at" timestamptz
);
create index "report_exports_tenant_idx" on "better_supabase"."report_exports" ("org_id", "created_at" desc);
create index "report_exports_requester_idx" on "better_supabase"."report_exports" ("requested_by") where "requested_by" is not null;
create index "report_exports_report_idx" on "better_supabase"."report_exports" ("report_id") where "report_id" is not null;
alter table "better_supabase"."report_exports" enable row level security;
revoke all on "better_supabase"."report_exports" from public, anon, authenticated;
grant select on "better_supabase"."report_exports" to authenticated;
grant all on "better_supabase"."report_exports" to service_role;
create policy bsb_report_exports_read on "better_supabase"."report_exports"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))) and "requested_by" = (select auth.uid()));


-- A filter literal: a quoted value, or a date from a token such as today,
-- today-3d, today+2w, today-1mo or today+1y.
create or replace function "better_supabase"."report_literal"(p_type text, p_value jsonb)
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
    raise exception 'a filter value must be a string, number or boolean' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a date filter value must be yyyy-mm-dd or a token such as today-7d' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'number' then
    if v_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'a number filter value must be a number' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  elsif p_type = 'boolean' then
    if v_text not in ('true', 'false') then
      raise exception 'a boolean filter value must be true or false' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
  end if;
  return quote_literal(v_text);
end;
$$;
revoke execute on function "better_supabase"."report_literal"(text, jsonb) from public, anon;
grant execute on function "better_supabase"."report_literal"(text, jsonb) to authenticated, service_role;

-- One node of a filter tree as a SQL condition over the table aliased t.
create or replace function "better_supabase"."report_filter_sql"(p_cfg jsonb, p_node jsonb, p_depth integer default 1)
returns text
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ops constant jsonb := '{"text":["contains","not_contains","starts_with","ends_with","is","is_not","empty","not_empty","is_any_of","is_none_of"],"number":["eq","neq","gt","gte","lt","lte","between","not_between","empty","not_empty"],"boolean":["is","is_not","empty","not_empty"],"date":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"],"timestamp":["is","is_not","is_before","is_after","is_on_or_before","is_on_or_after","between","not_between","empty","not_empty"]}'::jsonb;
  v_arity constant jsonb := '{"contains":"one","not_contains":"one","starts_with":"one","ends_with":"one","is":"one","is_not":"one","empty":"none","not_empty":"none","eq":"one","neq":"one","gt":"one","gte":"one","lt":"one","lte":"one","between":"range","not_between":"range","is_before":"one","is_after":"one","is_on_or_before":"one","is_on_or_after":"one","is_any_of":"many","is_none_of":"many"}'::jsonb;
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
  if p_depth > 6 then
    raise exception 'a filter nests at most 6 groups deep' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if jsonb_typeof(p_node) is distinct from 'object' then
    raise exception 'a filter node must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if p_node ->> 'type' = 'group' then
    if jsonb_typeof(p_node -> 'rules') is distinct from 'array' or coalesce(p_node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'a filter group needs a combinator of and or or, and a list of rules' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(p_node -> 'rules') e loop
      v_parts := v_parts || "better_supabase"."report_filter_sql"(p_cfg, v_child, p_depth + 1);
    end loop;
    if cardinality(v_parts) = 0 then
      return 'true';
    end if;
    return '(' || array_to_string(v_parts, case when coalesce(p_node ->> 'combinator', 'and') = 'or' then ' or ' else ' and ' end) || ')';
  end if;
  if p_node ->> 'type' is distinct from 'rule' or jsonb_typeof(p_node -> 'path') is distinct from 'array' or jsonb_array_length(p_node -> 'path') <> 1 then
    raise exception 'a filter rule needs a path of one column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_field := p_node -> 'path' ->> 0;
  v_ctype := p_cfg -> 'columns' ->> v_field;
  if v_ctype is null then
    raise exception 'a filter names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
  end if;
  v_op := coalesce(p_node ->> 'operator', '');
  if v_op = '' then
    return 'true';
  end if;
  if not (v_ops -> v_ctype) ? v_op then
    raise exception 'this operator does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_kind := v_arity ->> v_op;
  v_val := p_node -> 'value';
  v_col := 't.' || quote_ident(v_field);
  if v_kind = 'one' then
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val);
  elsif v_kind = 'many' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) not between 1 and 100 then
      raise exception 'this operator needs a list of 1 to 100 values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    select string_agg("better_supabase"."report_literal"(v_ctype, e.value), ', ') into v_lit from jsonb_array_elements(v_val) e;
  elsif v_kind = 'range' then
    if jsonb_typeof(v_val) is distinct from 'array' or jsonb_array_length(v_val) <> 2 then
      raise exception 'this operator needs two values' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_lit := "better_supabase"."report_literal"(v_ctype, v_val -> 0);
    v_lit2 := "better_supabase"."report_literal"(v_ctype, v_val -> 1);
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
    raise exception 'this operator is not supported' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  return case when coalesce((p_node ->> 'negated')::boolean, false) then 'not coalesce(' || v_expr || ', false)' else '(' || v_expr || ')' end;
end;
$$;
revoke execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) from public, anon;
grant execute on function "better_supabase"."report_filter_sql"(jsonb, jsonb, integer) to authenticated, service_role;

-- The SQL that runs a definition for one tenant: { entity, permission, limit,
-- columns, cells, totals }. cells groups the rows and totals aggregates all of
-- them. Pass an extra filter tree to narrow every group, as a dashboard does.
create or replace function "better_supabase"."compile_report"(definition jsonb, tenant text, extra_filter jsonb default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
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
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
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
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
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
revoke execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) from public, anon;
grant execute on function "better_supabase"."compile_report"(jsonb, text, jsonb) to authenticated, service_role;

-- { ok, issues } for a definition, without running it. The SQL refuses the
-- first problem it finds; the TypeScript check lists every one.
create or replace function "better_supabase"."check_report_definition"(definition jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_hint text;
begin
  perform "better_supabase"."compile_report"(check_report_definition.definition, 'check', null);
  return jsonb_build_object('ok', true, 'issues', '[]'::jsonb);
exception when others then
  get stacked diagnostics v_hint = pg_exception_hint;
  return jsonb_build_object('ok', false, 'issues', jsonb_build_array(jsonb_build_object('code', coalesce(v_hint, 'REPORT_DEFINITION_INVALID'), 'message', sqlerrm)));
end;
$$;
revoke execute on function "better_supabase"."check_report_definition"(jsonb) from public, anon;
grant execute on function "better_supabase"."check_report_definition"(jsonb) to authenticated, service_role;

-- Runs a definition for a tenant as the caller. Needs reports.read in the
-- tenant and the entity's own permission when it declares one; row level
-- security on the table decides the rows. Returns { entity, columns, cells,
-- totals, rowCount, truncated, empty }: empty is null when a row matched,
-- filtered when the caller sees rows the filters excluded, else no_rows.
create or replace function "better_supabase"."run_report"(tenant uuid, definition jsonb, extra_filter jsonb default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "better_supabase"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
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
revoke execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report"(uuid, jsonb, jsonb) to authenticated, service_role;
create or replace function "better_supabase"."save_report"(tenant uuid, name text, definition jsonb, visibility text default 'private', description text default null, report_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report.report_id;
  v_inserted boolean := save_report.report_id is null;
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.write'), false)) then
    raise exception 'saving a report needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report.visibility is null or save_report.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a report with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report.name is null or length(save_report.name) not between 1 and 200 then
    raise exception 'a report needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  perform "better_supabase"."compile_report"(save_report.definition, save_report.tenant::text, null);
  if v_id is not null then
    select * into v_row from "better_supabase"."reports" where "id" = v_id and "org_id" = save_report.tenant for update;
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report.expected_version is not null and v_row."updated_at" is distinct from save_report.expected_version then
      raise exception 'the report changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."reports" set "name" = save_report.name, "description" = save_report.description,
      "entity" = save_report.definition ->> 'entity', "definition" = save_report.definition,
      "visibility" = save_report.visibility, "updated_at" = now()
    where "id" = v_id;
  else
    insert into "better_supabase"."reports" ("org_id", "name", "description", "entity", "definition", "visibility", "owner_id")
    values (save_report.tenant, save_report.name, save_report.description, save_report.definition ->> 'entity', save_report.definition, save_report.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'entity', v_row."entity", 'definition', v_row."definition", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report"(report_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."reports" where "id" = delete_report.report_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'reports.read'), false)) then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this report' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."reports" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report"(uuid) to authenticated, service_role;

-- One report the caller sees, or null. It runs as invoker, so the read policy
-- decides which reports are visible.
create or replace function "better_supabase"."get_report"(report_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."reports" x where x."id" = get_report.report_id
$$;
revoke execute on function "better_supabase"."get_report"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_reports"(tenant uuid, entity text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'description', x."description", 'entity', x."entity", 'definition', x."definition", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."reports" x
  where x."org_id" = list_reports.tenant and (list_reports.entity is null or x."entity" = list_reports.entity)
$$;
revoke execute on function "better_supabase"."list_reports"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_reports"(uuid, text) to authenticated, service_role;

-- Runs a saved report as the caller, with an optional extra filter tree.
create or replace function "better_supabase"."run_saved_report"(report_id uuid, extra_filter jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."reports";
begin
  select * into v_row from "better_supabase"."reports" x where x."id" = run_saved_report.report_id;
  if not found then
    raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  return "better_supabase"."run_report"(v_row."org_id", v_row."definition", run_saved_report.extra_filter);
end;
$$;
revoke execute on function "better_supabase"."run_saved_report"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_saved_report"(uuid, jsonb) to authenticated, service_role;

-- Saves a dashboard and replaces its panels. panels is a list of { kind,
-- title, reportId or definition, options, width }.
create or replace function "better_supabase"."save_report_dashboard"(tenant uuid, name text, panels jsonb default '[]', visibility text default 'private', description text default null, dashboard_id uuid default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid := save_report_dashboard.dashboard_id;
  v_inserted boolean := save_report_dashboard.dashboard_id is null;
  v_row "better_supabase"."report_dashboards";
  v_panel jsonb;
  v_position integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.write'), false)) then
    raise exception 'saving a dashboard needs the reports.write permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if save_report_dashboard.visibility is null or save_report_dashboard.visibility not in ('private', 'tenant') then
    raise exception 'visibility must be private or tenant' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if save_report_dashboard.visibility = 'tenant' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_report_dashboard.tenant, 'reports.manage'), false)) then
    raise exception 'sharing a dashboard with the organization needs the reports.manage permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  end if;
  if save_report_dashboard.name is null or length(save_report_dashboard.name) not between 1 and 200 then
    raise exception 'a dashboard needs a name of 1 to 200 characters' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if jsonb_typeof(save_report_dashboard.panels) is distinct from 'array' or jsonb_array_length(save_report_dashboard.panels) > 50 then
    raise exception 'panels must be a list of at most 50 panels' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    if jsonb_typeof(v_panel) is distinct from 'object' or coalesce(v_panel ->> 'kind', '') not in ('number', 'table', 'pivot', 'bar', 'line', 'area', 'pie') then
      raise exception 'a panel needs a kind of number, table, pivot, bar, line, area, pie' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if (v_panel ->> 'reportId' is not null) = (v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object') then
      raise exception 'a panel names a saved report or holds a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
    if v_panel ->> 'reportId' is not null and not exists (
      select 1 from "better_supabase"."reports" z where z."id" = (v_panel ->> 'reportId')::uuid and z."org_id" = save_report_dashboard.tenant
        and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    ) then
      raise exception 'a panel names a report you cannot see' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if v_panel -> 'definition' is not null and jsonb_typeof(v_panel -> 'definition') = 'object' then
      perform "better_supabase"."compile_report"(v_panel -> 'definition', save_report_dashboard.tenant::text, null);
    end if;
    if coalesce((v_panel ->> 'width')::integer, 6) not between 1 and 12 then
      raise exception 'a panel''s width is 1 to 12' using errcode = '22023', hint = 'REPORT_INVALID';
    end if;
  end loop;
  if v_id is not null then
    select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id and "org_id" = save_report_dashboard.tenant for update;
    if not found then
      raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'reports.manage'), false)) then
      raise exception 'you cannot change this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
    end if;
    -- expected_version is the updatedAt the caller read.
    if save_report_dashboard.expected_version is not null and v_row."updated_at" is distinct from save_report_dashboard.expected_version then
      raise exception 'the dashboard changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
    end if;
    update "better_supabase"."report_dashboards" set "name" = save_report_dashboard.name, "description" = save_report_dashboard.description,
      "visibility" = save_report_dashboard.visibility, "updated_at" = now()
    where "id" = v_id;
    delete from "better_supabase"."report_panels" where "dashboard_id" = v_id;
  else
    insert into "better_supabase"."report_dashboards" ("org_id", "name", "description", "visibility", "owner_id")
    values (save_report_dashboard.tenant, save_report_dashboard.name, save_report_dashboard.description, save_report_dashboard.visibility, auth.uid())
    returning "id" into v_id;
  end if;
  for v_panel in select e.value from jsonb_array_elements(save_report_dashboard.panels) e loop
    insert into "better_supabase"."report_panels" ("org_id", "dashboard_id", "position", "kind", "title", "report_id", "definition", "options", "width")
    values (save_report_dashboard.tenant, v_id, v_position, v_panel ->> 'kind', coalesce(v_panel ->> 'title', ''), (v_panel ->> 'reportId')::uuid,
      case when jsonb_typeof(v_panel -> 'definition') = 'object' then v_panel -> 'definition' end,
      case when jsonb_typeof(v_panel -> 'options') = 'object' then v_panel -> 'options' else '{}'::jsonb end,
      coalesce((v_panel ->> 'width')::integer, 6));
    v_position := v_position + 1;
  end loop;
  if v_inserted then
    null;
  else
    null;
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = v_id;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'description', v_row."description", 'visibility', v_row."visibility", 'ownerId', v_row."owner_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."save_report_dashboard"(uuid, text, jsonb, text, text, uuid, timestamptz) to authenticated, service_role;

create or replace function "better_supabase"."delete_report_dashboard"(dashboard_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_dashboards";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."report_dashboards" where "id" = delete_report_dashboard.dashboard_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'reports.read'), false)) then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."org_id", 'reports.manage'), false)) then
    raise exception 'you cannot delete this dashboard' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  delete from "better_supabase"."report_dashboards" where "id" = v_row."id";
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_report_dashboard"(dashboard_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) from "better_supabase"."report_dashboards" x where x."id" = get_report_dashboard.dashboard_id
$$;
revoke execute on function "better_supabase"."get_report_dashboard"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_dashboard"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_report_dashboards"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'description', x."description", 'visibility', x."visibility", 'ownerId', x."owner_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = x."id"), '[]'::jsonb)) order by lower(x."name"), x."id"), '[]'::jsonb)
  from "better_supabase"."report_dashboards" x where x."org_id" = list_report_dashboards.tenant
$$;
revoke execute on function "better_supabase"."list_report_dashboards"(uuid) from public, anon;
grant execute on function "better_supabase"."list_report_dashboards"(uuid) to authenticated, service_role;

-- Runs every panel of a dashboard as the caller. extra_filters is an object of
-- entity key to filter tree, applied to the panels over that entity. A panel
-- the caller may not run (a denied entity, a report they cannot see) answers
-- { error } and the others still run.
create or replace function "better_supabase"."run_report_dashboard"(dashboard_id uuid, extra_filters jsonb default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_dash "better_supabase"."report_dashboards";
  v_panel "better_supabase"."report_panels";
  v_def jsonb;
  v_out jsonb := '[]'::jsonb;
  v_result jsonb;
  v_hint text;
  v_message text;
begin
  select * into v_dash from "better_supabase"."report_dashboards" x where x."id" = run_report_dashboard.dashboard_id;
  if not found then
    raise exception 'no such dashboard' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  for v_panel in select * from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id" order by y."position" loop
    v_result := null;
    v_hint := null;
    begin
      v_def := coalesce(v_panel."definition", (select z."definition" from "better_supabase"."reports" z where z."id" = v_panel."report_id"));
      if v_def is null then
        raise exception 'the panel''s report is gone or hidden from you' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
      end if;
      v_result := "better_supabase"."run_report"(v_dash."org_id", v_def, case when jsonb_typeof(run_report_dashboard.extra_filters) = 'object' then run_report_dashboard.extra_filters -> (v_def ->> 'entity') end);
    exception when others then
      get stacked diagnostics v_hint = pg_exception_hint;
      v_message := sqlerrm;
    end;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_panel."id", 'position', v_panel."position", 'kind', v_panel."kind", 'title', v_panel."title", 'reportId', v_panel."report_id", 'definition', v_panel."definition", 'options', v_panel."options", 'width', v_panel."width") || case when v_result is not null then jsonb_build_object('result', v_result)
      else jsonb_build_object('error', jsonb_build_object('code', coalesce(v_hint, 'REPORT_ERROR'), 'message', v_message)) end);
  end loop;
  return jsonb_build_object('dashboard', jsonb_build_object('id', v_dash."id", 'organizationId', v_dash."org_id", 'name', v_dash."name", 'description', v_dash."description", 'visibility', v_dash."visibility", 'ownerId', v_dash."owner_id", 'createdAt', v_dash."created_at", 'updatedAt', v_dash."updated_at", 'panels', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'position', y."position", 'kind', y."kind", 'title', y."title", 'reportId', y."report_id", 'definition', y."definition", 'options', y."options", 'width', y."width") order by y."position") from "better_supabase"."report_panels" y where y."dashboard_id" = v_dash."id"), '[]'::jsonb)) - 'panels', 'panels', v_out);
end;
$$;
revoke execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."run_report_dashboard"(uuid, jsonb) to authenticated, service_role;

-- Queues an export of a saved report or of a definition. Needs
-- reports_export. A job on the reports_export queue runs it as the requester.
create or replace function "better_supabase"."request_report_export"(tenant uuid, format text default 'csv', report_id uuid default null, definition jsonb default null, extra_filter jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_def jsonb := request_report_export.definition;
  v_row "better_supabase"."report_exports";
  v_report "better_supabase"."reports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', request_report_export.tenant, 'reports.export'), false)) then
    raise exception 'exporting a report needs the reports.export permission' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  if request_report_export.format is null or request_report_export.format not in ('csv', 'json') then
    raise exception 'format must be csv or json' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if (request_report_export.report_id is null) = (v_def is null) then
    raise exception 'export a saved report or a definition, not both and not neither' using errcode = '22023', hint = 'REPORT_INVALID';
  end if;
  if request_report_export.report_id is not null then
    select * into v_report from "better_supabase"."reports" z where z."id" = request_report_export.report_id and z."org_id" = request_report_export.tenant
      and (z."visibility" = 'tenant' or z."owner_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'));
    if not found then
      raise exception 'no such report' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
    end if;
    v_def := v_report."definition";
  end if;
  perform "better_supabase"."compile_report"(v_def, request_report_export.tenant::text, null);
  insert into "better_supabase"."report_exports" ("org_id", "report_id", "definition", "extra_filter", "format", "requested_by")
  values (request_report_export.tenant, request_report_export.report_id, v_def, request_report_export.extra_filter, request_report_export.format, auth.uid())
  returning * into v_row;
  null;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."request_report_export"(uuid, text, uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_report_export"(export_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'reportId', x."report_id", 'format', x."format", 'status', x."status", 'requestedBy', x."requested_by", 'rowCount', x."row_count", 'filePath', x."file_path", 'error', x."error", 'createdAt', x."created_at", 'finishedAt', x."finished_at") from "better_supabase"."report_exports" x where x."id" = get_report_export.export_id
$$;
revoke execute on function "better_supabase"."get_report_export"(uuid) from public, anon;
grant execute on function "better_supabase"."get_report_export"(uuid) to authenticated, service_role;

-- Service role: runs a queued export as the user who requested it, with their
-- claims and the authenticated role, so their permissions and policies apply.
-- Answers { id, format, name, result } or marks the export failed.
create or replace function "better_supabase"."run_report_export"(export_id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
  v_role text := current_user;
  v_claims text := current_setting('request.jwt.claims', true);
  v_result jsonb;
  v_message text;
  v_hint text;
  v_name text;
begin
  select * into v_row from "better_supabase"."report_exports" x where x."id" = run_report_export.export_id for update;
  if not found then
    raise exception 'no such export' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  if v_row."status" not in ('queued', 'running') then
    return jsonb_build_object('id', v_row."id", 'status', v_row."status");
  end if;
  update "better_supabase"."report_exports" set "status" = 'running' where "id" = v_row."id";
  begin
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_row."requested_by", 'role', 'authenticated', 'aud', 'authenticated')::text, true);
    set local role authenticated;
    v_result := "better_supabase"."run_report"(v_row."org_id", v_row."definition" || jsonb_build_object('limit', 5000), v_row."extra_filter");
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_message := sqlerrm;
    execute format('set local role %I', v_role);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end;
  if v_result is null then
    return "better_supabase"."fail_report_export"(v_row."id", coalesce(v_hint || ': ', '') || coalesce(v_message, 'the report returned nothing'));
  end if;
  select z."name" into v_name from "better_supabase"."reports" z where z."id" = v_row."report_id";
  return jsonb_build_object('id', v_row."id", 'format', v_row."format", 'name', coalesce(v_name, 'report'), 'result', v_result);
end;
$$;
revoke execute on function "better_supabase"."run_report_export"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."run_report_export"(uuid) to service_role;

create or replace function "better_supabase"."complete_report_export"(export_id uuid, file_path text, row_count integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'done', "file_path" = complete_report_export.file_path,
    "row_count" = complete_report_export.row_count, "finished_at" = now(), "error" = null
  where x."id" = complete_report_export.export_id and x."status" = 'running'
  returning * into v_row;
  if not found then
    raise exception 'no running export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."complete_report_export"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."complete_report_export"(uuid, text, integer) to service_role;

create or replace function "better_supabase"."fail_report_export"(export_id uuid, message text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."report_exports";
begin
  update "better_supabase"."report_exports" x set "status" = 'failed', "error" = left(coalesce(fail_report_export.message, 'failed'), 2000), "finished_at" = now()
  where x."id" = fail_report_export.export_id and x."status" in ('queued', 'running')
  returning * into v_row;
  if not found then
    raise exception 'no open export has this id' using errcode = 'P0002', hint = 'REPORT_NOT_FOUND';
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'reportId', v_row."report_id", 'format', v_row."format", 'status', v_row."status", 'requestedBy', v_row."requested_by", 'rowCount', v_row."row_count", 'filePath', v_row."file_path", 'error', v_row."error", 'createdAt', v_row."created_at", 'finishedAt', v_row."finished_at");
end;
$$;
revoke execute on function "better_supabase"."fail_report_export"(uuid, text) from public, anon, authenticated;
grant execute on function "better_supabase"."fail_report_export"(uuid, text) to service_role;

-- The declared entities and their columns, for pickers.
create or replace function "better_supabase"."report_entities"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."report_entities"() from public, anon;
grant execute on function "better_supabase"."report_entities"() to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."reports" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."reports" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."reports" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."reports" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_dashboards" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_dashboards" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_dashboards" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_dashboards" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_panels" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_panels" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_panels" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_panels" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."report_exports" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('reports.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."report_exports" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."report_exports" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."report_exports" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "report_panels_tenant_idx" on "better_supabase"."report_panels" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."reports"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."report_dashboards"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What reports declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_reports"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_reports"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_reports"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_196_reports.sql
-- better-supabase module: reports
-- @bsb-block-data reports
-- @bsb-hash sha256:313f8ff81c6572274c0ecb427137a61a7e8c2f0cd9f7bc4103d0517148bb4e7b
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
