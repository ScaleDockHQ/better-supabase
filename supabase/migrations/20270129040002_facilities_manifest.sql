SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_facilities()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"facilities","level":5,"tables":[
  {"name":"better_supabase.maintenance_requests","table":"\"better_supabase\".\"maintenance_requests\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_request_claims","table":"\"better_supabase\".\"maintenance_request_claims\"","user":"holder_id","tenant":"tenant_id","export":false},
  {"name":"better_supabase.maintenance_request_specification_lines","table":"\"better_supabase\".\"maintenance_request_specification_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_request_blockers","table":"\"better_supabase\".\"maintenance_request_blockers\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.maintenance_request_holds","table":"\"better_supabase\".\"maintenance_request_holds\"","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_request_material_lines","table":"\"better_supabase\".\"maintenance_request_material_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_request_checklist_items","table":"\"better_supabase\".\"maintenance_request_checklist_items\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_request_assignees","table":"\"better_supabase\".\"maintenance_request_assignees\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_facilities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_facilities"() TO "service_role";
