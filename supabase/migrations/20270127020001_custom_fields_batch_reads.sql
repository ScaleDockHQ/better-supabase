SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.get_field_values_for_subjects (
  tenant       uuid,
  subject_type text,
  subject_ids  text[],
  legal_entity uuid   DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."get_field_values_for_subjects"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION better_supabase.get_field_values_for_subjects (
  tenant       uuid,
  subject_type text,
  subject_ids  text[],
  legal_entity uuid   DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_ids text[];
  v_values jsonb;
  v_nonempty text[];
  v_subject text;
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(get_field_values_for_subjects.subject_ids, '{}'::text[])) u
    where u is not null
    limit 201
  ) s;
  if cardinality(v_ids) > 200 then
    raise exception 'at most 200 distinct subject ids per batch' using errcode = '22023', hint = 'CUSTOM_FIELD_INVALID';
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or (case when get_field_values_for_subjects.subject_type in ('drive_node') then case get_field_values_for_subjects.subject_type
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (req.id)::uuid and s."tenant_id" = get_field_values_for_subjects.tenant and (coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    else false
  end else coalesce(better_supabase.can('tenant', get_field_values_for_subjects.tenant, 'custom_fields.read'), false) end)
  ),
  grouped as (
    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v."id",
          'text', v."value_text",
          'definitionId', d."id",
          'key', d."key",
          'label', d."label",
          'type', d."type",
          'rank', d."rank"
        )
        order by d."rank" collate "C", d."key", v."id"
      ) as items
    from (
      select distinct on (x."subject_id", x."definition_id") x.*
      from allowed a_le
      join "better_supabase"."field_values" x
        on x."tenant_id" = get_field_values_for_subjects.tenant
       and x."subject_type" = get_field_values_for_subjects.subject_type
       and x."subject_id" = a_le.id
      where x.legal_entity_id is null
         or x.legal_entity_id = get_field_values_for_subjects.legal_entity
      order by x."subject_id", x."definition_id", x.legal_entity_id nulls last
    ) v
    join allowed a on a.id = v."subject_id"
    join "better_supabase"."field_definitions" d
      on d."id" = v."definition_id"
     and d."tenant_id" = get_field_values_for_subjects.tenant
     and d."entity" = get_field_values_for_subjects.subject_type
    where not coalesce(d."sensitive", false) and not coalesce(d."encrypted", false)
      and (d."scope_type" is null or case get_field_values_for_subjects.subject_type when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (a.id)::uuid and ((d."scope_type" = 'pipeline' and s."pipeline_id"::text = d."scope_id"))) else false end)
    group by a.id
  )
  select
    coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb),
    coalesce(array_agg(g.subject_id order by g.subject_id) filter (where g.subject_id is not null), '{}'::text[])
  into v_values, v_nonempty
  from requested req
  left join grouped g on g.subject_id = req.id;
  if cardinality(v_nonempty) > 0 then
    foreach v_subject in array v_nonempty loop
      perform "better_supabase"."record_subject_read"(get_field_values_for_subjects.subject_type, v_subject, null, 'custom-fields', 'get_field_values_for_subjects');
    end loop;
  end if;
  return v_values;
end;
$function$;

REVOKE ALL ON FUNCTION "api"."get_field_values_for_subjects"(uuid, text, text[], uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."get_field_values_for_subjects"(uuid, text, text[], uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."get_field_values_for_subjects"(uuid, text, text[], uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."get_field_values_for_subjects"(uuid, text, text[], uuid) TO "authenticated", "service_role";
