SET local check_function_bodies = off;

ALTER TABLE "better_supabase"."field_definitions"
  ADD COLUMN "scope_type" text;

ALTER TABLE "better_supabase"."field_definitions"
  ADD COLUMN "scope_id" text;

CREATE OR REPLACE FUNCTION api.field_filter_subjects (
  tenant       uuid,
  subject_type text,
  fields       jsonb
)
  RETURNS SETOF text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select * from "better_supabase"."field_filter_subjects"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.field_sort_definition (
  tenant       uuid,
  subject_type text,
  key          text
)
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."field_sort_definition"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.field_sort_value (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  definition   uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."field_sort_value"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.list_subject_field_definitions (
  tenant       uuid,
  subject_type text,
  subject_id   text
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_subject_field_definitions"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.scope_field_definition (
  definition uuid,
  scope_type text,
  scope_id   text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."scope_field_definition"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION better_supabase.field_filter_subjects (
  tenant       uuid,
  subject_type text,
  fields       jsonb
)
  RETURNS SETOF text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_filter_subjects.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if jsonb_typeof(field_filter_subjects.fields) is distinct from 'object' then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  return query
  select m.subject_id from (
    select y."subject_id" as subject_id, count(distinct f.key) as n
    from jsonb_each(field_filter_subjects.fields) f
    join "better_supabase"."field_definitions" d on d."tenant_id" = field_filter_subjects.tenant
      and d."entity" = field_filter_subjects.subject_type and d."key" = f.key and not d."sensitive" and not coalesce(d."encrypted", false)
    join "better_supabase"."field_values" y on y."definition_id" = d."id"
      and y."tenant_id" = field_filter_subjects.tenant
      and y."subject_type" = field_filter_subjects.subject_type
      and (d."scope_type" is null or case field_filter_subjects.subject_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (y."subject_id")::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end)
      and y."value_text" = any(case when jsonb_typeof(f.value) = 'array' then array(select jsonb_array_elements_text(f.value)) else array[f.value #>> '{}'] end)
    group by y."subject_id"
  ) m
  where m.n = (select count(*) from jsonb_each(field_filter_subjects.fields));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.field_sort_definition (
  tenant       uuid,
  subject_type text,
  key          text
)
  RETURNS uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_id uuid;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_definition.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  select d."id" into v_id from "better_supabase"."field_definitions" d
  where d."tenant_id" = field_sort_definition.tenant and d."entity" = field_sort_definition.subject_type
    and d."key" = field_sort_definition.key and not d."sensitive" and not coalesce(d."encrypted", false);
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.field_sort_value (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  definition   uuid
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select y."value_text" from "better_supabase"."field_values" y
  join "better_supabase"."field_definitions" d on d."id" = y."definition_id"
  where y."tenant_id" = field_sort_value.tenant and y."subject_type" = field_sort_value.subject_type
    and y."subject_id" = field_sort_value.subject_id and y."definition_id" = field_sort_value.definition
    and not d."sensitive" and not coalesce(d."encrypted", false)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', field_sort_value.tenant, 'custom_fields.read'), false))
  limit 1
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_field_definition (
  id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."field_definitions"%rowtype;
begin
  select * into v_row from "better_supabase"."field_definitions" d where d."id" = get_field_definition.id;
  if not found then
    return null;
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  return jsonb_build_object(
    'id', v_row."id",
    'entity', v_row."entity",
    'key', v_row."key",
    'label', v_row."label",
    'type', v_row."type",
    'required', v_row."required",
    'sensitive', v_row."sensitive",
    'encrypted', v_row."encrypted",
    'pack', v_row."pack",
    'packVersion', v_row."pack_version",
    'scopeType', v_row."scope_type",
    'scopeId', v_row."scope_id",
    'archivedAt', v_row."archived_at",
    'rank', v_row."rank"
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_field_values (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  legal_entity uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_values jsonb;
  v_key text;
  v_read jsonb;
begin
  v_key := "better_supabase"."field_key"('tenant:' || get_field_values.tenant::text, false);
  select coalesce(jsonb_agg(jsonb_build_object('id', v."id", 'text', case when coalesce(d."encrypted", false) then "better_supabase"."field_open"(v_key, v."value_text") else v."value_text" end)), '[]'::jsonb),
    jsonb_agg(v."id") filter (where coalesce(d."encrypted", false) or coalesce(d."sensitive", false))
  into v_values, v_read
  from (select distinct on (x."definition_id") x.* from "better_supabase"."field_values" x
    where x."tenant_id" = get_field_values.tenant
      and x."subject_type" = get_field_values.subject_type
      and x."subject_id" = get_field_values.subject_id
      and (x.legal_entity_id is null or x.legal_entity_id = get_field_values.legal_entity)
    order by x."definition_id", x.legal_entity_id nulls last) v
  left join "better_supabase"."field_definitions" d on d."id" = v."definition_id"
  where v."tenant_id" = get_field_values.tenant
    and v."subject_type" = get_field_values.subject_type
    and v."subject_id" = get_field_values.subject_id
    and (d."scope_type" is null or case v."subject_type" when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v."subject_id")::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end)
    and (auth.role() = 'service_role' or (case when get_field_values.subject_type in ('drive_node') then case get_field_values.subject_type
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (get_field_values.subject_id)::uuid and s."tenant_id" = get_field_values.tenant and (coalesce(better_supabase.can('tenant', get_field_values.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    else false
  end else coalesce(better_supabase.can('tenant', get_field_values.tenant, 'custom_fields.read'), false) end))
    and (not coalesce(d."sensitive", false)
        or coalesce(better_supabase.can('tenant', v."tenant_id", coalesce(d."permission", 'custom_fields.read_sensitive')), false));
  if v_read is not null then
    perform better_supabase.audit_event(
    event_type => 'field_value.viewed',
    category => 'read',
    target_type => 'field_value',
    record_id => get_field_values.subject_id,
    summary => 'Read ' || jsonb_array_length(v_read)::text || ' protected field value(s) of ' || get_field_values.subject_type,
    tenant => (get_field_values.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', get_field_values.tenant, 'subjectType', get_field_values.subject_type, 'subjectId', get_field_values.subject_id, 'ids', v_read)
  );
  end if;
  if jsonb_array_length(v_values) > 0 then
    perform "better_supabase"."record_subject_read"(get_field_values.subject_type, get_field_values.subject_id, null, 'custom-fields', 'get_field_values');
  end if;
  return v_values;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.import_field_value (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_tenant uuid := (import_field_value.item ->> 'tenant')::uuid;
  v_scope text := coalesce(import_field_value.item ->> 'scope', '');
  v_data jsonb := import_field_value.item -> 'data';
  v_reference jsonb := v_data -> 'subject';
  v_type text := nullif(v_data ->> 'subjectType', '');
  v_subject text := nullif(v_data ->> 'subjectId', '');
  v_field text := v_data ->> 'field';
  v_value text;
  v_definition uuid;
  v_field_type text;
  v_entity uuid;
  v_row uuid;
begin
  if jsonb_typeof(v_data -> 'value') in ('object', 'array', 'null') or (v_data -> 'value') is null then
    raise exception 'a field value needs a value of text, a number or a boolean' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  v_value := v_data ->> 'value';
  if v_field is null or v_field = '' then
    raise exception 'a field value needs the key of its field' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_entity := nullif(v_data ->> 'legalEntityId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'legalEntityId must be a uuid' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if v_reference is not null then
    if jsonb_typeof(v_reference) is distinct from 'object' then
      raise exception 'subject is { entity, key }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    select x."subject_type", x."subject_id" into v_type, v_subject
    from "better_supabase"."import_records" x
    join "better_supabase"."import_runs" u on u."id" = import_field_value.run
    where x."tenant_id" = v_tenant and x."source" = u."source"
      and x."scope" = v_scope
      and x."entity" = v_reference ->> 'entity' and x."external_key" = v_reference ->> 'key'
      and x."role" = 'primary';
    if not found then
      raise exception 'the record isn''t in the import record map; import it first' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
  end if;
  if v_type is null or v_subject is null then
    raise exception 'a field value needs a subject: { entity, key }, or subjectType and subjectId' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_type is null or v_type <> all (array['message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'rfq', 'till', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'expense_report', 'expense_line', 'donation_fund', 'warranty_claim', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'inspection', 'inspection_program', 'inspection_finding', 'form', 'meeting', 'meeting_decision', 'maintenance_plan', 'dam_usage_right', 'lims_sample', 'tax_code', 'production_order', 'work_center', 'bank_account', 'care_plan', 'incident', 'advisory', 'advisory_product', 'vulnerability', 'content_entry', 'document', 'customer', 'drive_node', 'organization', 'application', 'change_request', 'project', 'task']::text[]) then
    raise exception 'the entity is not a registered subject type' using errcode = '22023', hint = 'CUSTOM_FIELD_ENTITY_UNKNOWN';
  end if;
  select d."id", d."type" into v_definition, v_field_type
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = v_tenant and d."entity" = v_type and d."key" = v_field;
  if not found then
    raise exception 'no field definition with this key on the subject type' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if not (case v_field_type when 'bsn' then "better_supabase"."bsb_valid_bsn"(v_value) when 'iban' then "better_supabase"."bsb_valid_iban"(v_value) when 'phone_e164' then v_value ~* '^\+[1-9][0-9]{1,14}$' else true end) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not ((d."scope_type" is null or case v_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_subject)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end))) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select y."id" into v_row from "better_supabase"."field_values" y
  where y."tenant_id" = v_tenant and y."subject_type" = v_type and y."subject_id" = v_subject and y."definition_id" = v_definition
    and coalesce(y.legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid) = coalesce(v_entity, '00000000-0000-0000-0000-000000000000'::uuid);
  if found then
    update "better_supabase"."field_values" set "value_text" = case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, v_value) else v_value end where "id" = v_row;
  else
    insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text", legal_entity_id)
    values (v_tenant, v_definition, v_type, v_subject, case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, v_value) else v_value end, v_entity)
    returning "id" into v_row;
  end if;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', v_row, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || v_row::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('subjectId', v_row::text, 'subjectType', 'field_value');
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_field_definitions (
  tenant           uuid,
  entity           text,
  include_archived boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_field_definitions.tenant
    and d."entity" = list_field_definitions.entity
    and (coalesce(list_field_definitions.include_archived, false) or d."archived_at" is null)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_field_definitions.tenant, 'custom_fields.read'), false))
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_subject_field_definitions (
  tenant       uuid,
  subject_type text,
  subject_id   text
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) order by d."rank" collate "C", d."key"), '[]'::jsonb)
  from "better_supabase"."field_definitions" d
  where d."tenant_id" = list_subject_field_definitions.tenant
    and d."entity" = list_subject_field_definitions.subject_type
    and d."archived_at" is null
    and (d."scope_type" is null or case list_subject_field_definitions.subject_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (list_subject_field_definitions.subject_id)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end)
    and (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', list_subject_field_definitions.tenant, 'custom_fields.read'), false))
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_deals (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_deals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_offset integer := greatest(coalesce((v_filters ->> 'offset')::integer, 0), 0);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
  v_field_sort uuid;
begin
  if jsonb_typeof(v_filters -> 'fields') not in ('object', 'null') and (v_filters -> 'fields' is not null and jsonb_typeof(v_filters -> 'fields') <> 'null' and not (jsonb_typeof(v_filters -> 'fields') = 'array' and jsonb_array_length(v_filters -> 'fields') = 0)) then
    raise exception 'fields is an object of field key to value' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  if v_filters ->> 'sort' in ('field', 'fieldNumber') then
    v_field_sort := "better_supabase"."field_sort_definition"(page_deals.tenant, 'deal', v_filters ->> 'sortField');
    if v_field_sort is null then
      raise exception 'sortField is the key of a field of deal that is neither sensitive nor encrypted' using errcode = '22023', hint = 'DEAL_INVALID';
    end if;
  end if;
  if v_filters ? 'after' and v_filters ? 'offset' then
    raise exception 'after and offset are two ways to page; pass one' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('outcome', 'stageId', 'ownerId', 'priority', 'motion', 'forecast') then
      raise exception 'facet is one of outcome, stageId, ownerId, priority, motion, forecast' using errcode = '22023', hint = 'DEAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'outcome' then (x."outcome"::text)::text when 'stageId' then (x."stage_id"::text)::text when 'ownerId' then (x."owner_id"::text)::text when 'priority' then (x."priority"::text)::text when 'motion' then (x."motion"::text)::text when 'forecast' then (x."forecast_category"::text)::text end) as v
      from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'closeOn', 'amount', 'name', 'field', 'fieldNumber') then
    raise exception 'sort is one of createdAt, closeOn, amount, name, field, fieldNumber' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'closeOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."expected_close_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."expected_close_on", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."expected_close_on" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'closeOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."expected_close_on")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."expected_close_on" <= (v_after ->> 0)::date and ((x."expected_close_on" < (v_after ->> 0)::date) or (x."expected_close_on" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."expected_close_on" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."amount", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."amount" asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'amount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."amount")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (x."amount" <= (v_after ->> 0)::bigint and ((x."amount" < (v_after ->> 0)::bigint) or (x."amount" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."amount" desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'field' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), ''))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), ''), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), '') asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'field' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), ''))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), '') <= (v_after ->> 0)::text and ((coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), '') < (v_after ->> 0)::text) or (coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), '') = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(lower("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort)), '') desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'fieldNumber' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric), x."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric) asc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  elsif v_sort = 'fieldNumber' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DEAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('number', x."number"::text, 'amount', x."amount"::text, 'existing_amount', x."existing_amount"::text, 'list_total', x."list_total"::text, 'discount_total', x."discount_total"::text, 'subtotal', x."subtotal"::text, 'tax_total', x."tax_total"::text, 'total', x."total"::text) || jsonb_build_object(
      'contacts', coalesce((select jsonb_agg(jsonb_build_object('type', ck."contact_type", 'id', ck."contact_id", 'role', ck."role", 'primary', ck."is_primary") order by ck."is_primary" desc, ck."contact_id") from "better_supabase"."deal_contacts" ck where ck."deal_id" = x."id"), '[]'::jsonb),
      'members', coalesce((select jsonb_agg(jsonb_build_object('userId', cm."user_id", 'role', cm."role") order by cm."user_id") from "better_supabase"."deal_members" cm where cm."deal_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
        and (v_after is null or (coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric) <= (v_after ->> 0)::numeric and ((coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric) < (v_after ->> 0)::numeric) or (coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric) = (v_after ->> 0)::numeric and x."id" > (v_after ->> 1)::uuid))))
      order by coalesce(case when "better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort) ~ '^-?[0-9]+(\.[0-9]+)?$' then ("better_supabase"."field_sort_value"(x."tenant_id", 'deal', (x."id")::text, v_field_sort))::numeric end, '-Infinity'::numeric) desc, x."id" asc
      limit v_limit + 1 offset v_offset
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."deals" x
      where x."tenant_id" = page_deals.tenant
        and x."archived_at" is null
        and (not (v_filters -> 'pipelineId' is not null and jsonb_typeof(v_filters -> 'pipelineId') <> 'null' and not (jsonb_typeof(v_filters -> 'pipelineId') = 'array' and jsonb_array_length(v_filters -> 'pipelineId') = 0)) or x."pipeline_id"::text = any((case when jsonb_typeof(v_filters -> 'pipelineId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pipelineId')) else array[v_filters ->> 'pipelineId'] end)::text[]))
        and (not (v_filters -> 'stageId' is not null and jsonb_typeof(v_filters -> 'stageId') <> 'null' and not (jsonb_typeof(v_filters -> 'stageId') = 'array' and jsonb_array_length(v_filters -> 'stageId') = 0)) or x."stage_id"::text = any((case when jsonb_typeof(v_filters -> 'stageId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'stageId')) else array[v_filters ->> 'stageId'] end)::text[]))
        and (not (v_filters -> 'outcome' is not null and jsonb_typeof(v_filters -> 'outcome') <> 'null' and not (jsonb_typeof(v_filters -> 'outcome') = 'array' and jsonb_array_length(v_filters -> 'outcome') = 0)) or x."outcome"::text = any((case when jsonb_typeof(v_filters -> 'outcome') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'outcome')) else array[v_filters ->> 'outcome'] end)::text[]))
        and (not (v_filters -> 'ownerId' is not null and jsonb_typeof(v_filters -> 'ownerId') <> 'null' and not (jsonb_typeof(v_filters -> 'ownerId') = 'array' and jsonb_array_length(v_filters -> 'ownerId') = 0)) or x."owner_id"::text = any((case when jsonb_typeof(v_filters -> 'ownerId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'ownerId')) else array[v_filters ->> 'ownerId'] end)::text[]))
        and (not (v_filters -> 'motion' is not null and jsonb_typeof(v_filters -> 'motion') <> 'null' and not (jsonb_typeof(v_filters -> 'motion') = 'array' and jsonb_array_length(v_filters -> 'motion') = 0)) or x."motion"::text = any((case when jsonb_typeof(v_filters -> 'motion') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'motion')) else array[v_filters ->> 'motion'] end)::text[]))
        and (not (v_filters -> 'priority' is not null and jsonb_typeof(v_filters -> 'priority') <> 'null' and not (jsonb_typeof(v_filters -> 'priority') = 'array' and jsonb_array_length(v_filters -> 'priority') = 0)) or x."priority"::text = any((case when jsonb_typeof(v_filters -> 'priority') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'priority')) else array[v_filters ->> 'priority'] end)::text[]))
        and (not (v_filters -> 'forecast' is not null and jsonb_typeof(v_filters -> 'forecast') <> 'null' and not (jsonb_typeof(v_filters -> 'forecast') = 'array' and jsonb_array_length(v_filters -> 'forecast') = 0)) or x."forecast_category"::text = any((case when jsonb_typeof(v_filters -> 'forecast') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'forecast')) else array[v_filters ->> 'forecast'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (not (v_filters -> 'companyId' is not null and jsonb_typeof(v_filters -> 'companyId') <> 'null' and not (jsonb_typeof(v_filters -> 'companyId') = 'array' and jsonb_array_length(v_filters -> 'companyId') = 0)) or x."company_id"::text = any((case when jsonb_typeof(v_filters -> 'companyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'companyId')) else array[v_filters ->> 'companyId'] end)::text[]))
        and (v_search is null or x."name" ilike v_search or x."identifier" ilike v_search)
        and (jsonb_typeof(v_filters -> 'fields') is distinct from 'object' or x."id" = any(array(select (case when s ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then s::uuid end) from "better_supabase"."field_filter_subjects"(page_deals.tenant, 'deal', v_filters -> 'fields') s)))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_field_definitions (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_field_definitions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_offset integer := greatest(coalesce((v_filters ->> 'offset')::integer, 0), 0);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', page_field_definitions.tenant, 'custom_fields.read'), false)) then
    raise exception 'not allowed to read custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if v_filters ? 'after' and v_filters ? 'offset' then
    raise exception 'after and offset are two ways to page; pass one' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('entity', 'type') then
      raise exception 'facet is one of entity, type' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
    end if;
    with s as (
      select (case v_facet when 'entity' then (d."entity")::text when 'type' then (d."type"::text)::text end) as v
      from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('key', 'label', 'type', 'rank') then
    raise exception 'sort is one of key, label, type, rank' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by d."entity" asc, d."key" asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'key' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."key" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."key" = (v_after ->> 1)::text and d."id" > (v_after ->> 2)::uuid))))
      order by d."entity" desc, d."key" asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label"), d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(d."label") asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'label' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((lower(d."label"))::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (lower(d."label") <= (v_after ->> 0)::text and ((lower(d."label") < (v_after ->> 0)::text) or (lower(d."label") = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by lower(d."label") desc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text, d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by d."type"::text asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'type' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."type"::text)::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."type"::text <= (v_after ->> 0)::text and ((d."type"::text < (v_after ->> 0)::text) or (d."type"::text = (v_after ->> 0)::text and d."id" > (v_after ->> 1)::uuid))))
      order by d."type"::text desc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity", d."rank" collate "C", d."key", d."id") > ((v_after ->> 0)::text, (v_after ->> 1)::text, (v_after ->> 2)::text, (v_after ->> 3)::uuid))
      order by d."entity" asc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  elsif v_sort = 'rank' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 4) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object(
    'id', d."id",
    'entity', d."entity",
    'key', d."key",
    'label', d."label",
    'type', d."type",
    'required', d."required",
    'sensitive', d."sensitive",
    'encrypted', d."encrypted",
    'pack', d."pack",
    'packVersion', d."pack_version",
    'scopeType', d."scope_type",
    'scopeId', d."scope_id",
    'archivedAt', d."archived_at",
    'rank', d."rank"
  ) as j, jsonb_build_array((d."entity")::text, (d."rank" collate "C")::text, (d."key")::text, (d."id")::text) as k
    from (
      select * from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
        and (v_after is null or (d."entity" <= (v_after ->> 0)::text and ((d."entity" < (v_after ->> 0)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" > (v_after ->> 1)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" > (v_after ->> 2)::text) or (d."entity" = (v_after ->> 0)::text and d."rank" collate "C" = (v_after ->> 1)::text and d."key" = (v_after ->> 2)::text and d."id" > (v_after ->> 3)::uuid))))
      order by d."entity" desc, d."rank" collate "C" asc, d."key" asc, d."id" asc
      limit v_limit + 1 offset v_offset
    ) d
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."field_definitions" d
      where d."tenant_id" = page_field_definitions.tenant
        and (not (v_filters -> 'entity' is not null and jsonb_typeof(v_filters -> 'entity') <> 'null' and not (jsonb_typeof(v_filters -> 'entity') = 'array' and jsonb_array_length(v_filters -> 'entity') = 0)) or (d."entity")::text = any((case when jsonb_typeof(v_filters -> 'entity') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'entity')) else array[v_filters ->> 'entity'] end)::text[]))
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or d."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'sensitive') = 'array' then v_filters #>> '{sensitive,0}' else v_filters ->> 'sensitive' end, '') = 'true', false) or d."sensitive")
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false) or d."archived_at" is null)
        and (v_search is null or d."key" ilike v_search or d."label" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.scope_field_definition (
  definition uuid,
  scope_type text,
  scope_id   text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_tenant uuid;
  v_entity text;
  v_before text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select d."tenant_id", d."entity" into v_tenant, v_entity from "better_supabase"."field_definitions" d where d."id" = scope_field_definition.definition;
  if not found then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.read'), false)) then
    raise exception 'field not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to manage custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if (scope_field_definition.scope_type is null) <> (scope_field_definition.scope_id is null) then
    raise exception 'a scope needs both a scope type and a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
  end if;
  if scope_field_definition.scope_type is not null then
    if btrim(scope_field_definition.scope_id) = '' then
      raise exception 'a scope needs a scope id' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
    if not (case v_entity when 'deal' then scope_field_definition.scope_type = any(array['pipeline']) else false end) then
      raise exception 'this record type has no scope of that type' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_INVALID';
    end if;
  end if;
  update "better_supabase"."field_definitions" set "scope_type" = scope_field_definition.scope_type, "scope_id" = scope_field_definition.scope_id
  where "id" = scope_field_definition.definition;
  perform "better_supabase".emit_event('field_definition.updated', jsonb_build_object('organizationId', v_tenant, 'id', scope_field_definition.definition, 'entity', v_entity), 'custom-fields/' || scope_field_definition.definition::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', scope_field_definition.definition);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_field_value (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  definition   uuid,
  value        text,
  legal_entity uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', set_field_value.tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (case set_field_value.subject_type
    when 'drive_node' then coalesce("better_supabase"."can_subject"(set_field_value.subject_type, set_field_value.subject_id, 'fields'), false)
    else true
  end) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."archived_at" is not null) then
    raise exception 'field is archived; restore it first' using errcode = '55000', hint = 'CUSTOM_FIELD_ARCHIVED';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(set_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(set_field_value.value) when 'phone_e164' then set_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and not ((d."scope_type" is null or case set_field_value.subject_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (set_field_value.subject_id)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end))) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  insert into "better_supabase"."field_values" ("tenant_id", "definition_id", "subject_type", "subject_id", "value_text", legal_entity_id)
  values (set_field_value.tenant, set_field_value.definition, set_field_value.subject_type, set_field_value.subject_id, case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = set_field_value.definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || set_field_value.tenant::text, set_field_value.value) else set_field_value.value end, set_field_value.legal_entity)
  on conflict ("tenant_id", "subject_type", "subject_id", "definition_id", (coalesce(legal_entity_id, '00000000-0000-0000-0000-000000000000'::uuid)))
  do update set "value_text" = excluded."value_text"
  returning "id" into v_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', set_field_value.tenant, 'id', v_id, 'subjectType', set_field_value.subject_type, 'subjectId', set_field_value.subject_id), 'field-values/' || v_id::text, (set_field_value.tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', v_id);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.update_field_value (
  value_id uuid,
  value    text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_type text;
  v_subject text;
  v_definition uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."tenant_id", v."subject_type", v."subject_id", v."definition_id"
  into v_tenant, v_type, v_subject, v_definition
  from "better_supabase"."field_values" v where v."id" = update_field_value.value_id;
  if not found then
    raise exception 'field value not found' using errcode = 'P0002', hint = 'CUSTOM_FIELD_VALUE_NOT_FOUND';
  end if;
  if not (auth.role() = 'service_role' or coalesce(better_supabase.can('tenant', v_tenant, 'custom_fields.manage'), false)) then
    raise exception 'not allowed to set custom fields' using errcode = '42501', hint = 'CUSTOM_FIELD_FORBIDDEN';
  end if;
  if not (case v_type
    when 'drive_node' then coalesce("better_supabase"."can_subject"(v_type, v_subject, 'fields'), false)
    else true
  end) then
    raise exception 'not allowed to set fields on this record' using errcode = '42501', hint = 'FIELD_SUBJECT_FORBIDDEN';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not (case d."type" when 'bsn' then "better_supabase"."bsb_valid_bsn"(update_field_value.value) when 'iban' then "better_supabase"."bsb_valid_iban"(update_field_value.value) when 'phone_e164' then update_field_value.value ~* '^\+[1-9][0-9]{1,14}$' else true end)) then
    raise exception 'the value doesn''t match the field''s format' using errcode = '22023', hint = 'CUSTOM_FIELD_VALUE_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and not ((d."scope_type" is null or case v_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_subject)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end))) then
    raise exception 'the field is scoped to another parent than this record''s' using errcode = '22023', hint = 'CUSTOM_FIELD_SCOPE_MISMATCH';
  end if;
  update "better_supabase"."field_values" set "value_text" = case when exists (select 1 from "better_supabase"."field_definitions" d where d."id" = v_definition and d."encrypted") then "better_supabase"."field_encrypt"('tenant:' || v_tenant::text, update_field_value.value) else update_field_value.value end
  where "id" = update_field_value.value_id;
  perform "better_supabase".emit_event('field_value.set', jsonb_build_object('organizationId', v_tenant, 'id', update_field_value.value_id, 'subjectType', v_type, 'subjectId', v_subject), 'field-values/' || update_field_value.value_id::text, (v_tenant)::text, null, 'better-supabase/custom-fields');
  return jsonb_build_object('id', update_field_value.value_id);
end;
$function$;

REVOKE ALL ON FUNCTION "api"."field_filter_subjects"(uuid, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."field_filter_subjects"(uuid, text, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."field_sort_definition"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."field_sort_definition"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."field_sort_value"(uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."field_sort_value"(uuid, text, text, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_subject_field_definitions"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_subject_field_definitions"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."scope_field_definition"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."scope_field_definition"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."field_filter_subjects"(uuid, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."field_filter_subjects"(uuid, text, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."field_sort_definition"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."field_sort_definition"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."field_sort_value"(uuid, text, text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."field_sort_value"(uuid, text, text, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_subject_field_definitions"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_subject_field_definitions"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."scope_field_definition"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."scope_field_definition"(uuid, text, text) TO "authenticated", "service_role";
