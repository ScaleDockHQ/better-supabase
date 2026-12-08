SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.renew_workflow_run_dispatch (
  run   uuid,
  lease integer DEFAULT 60
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."renew_workflow_run_dispatch"($1, $2) $function$;

CREATE OR REPLACE FUNCTION better_supabase.renew_workflow_run_dispatch (
  run   uuid,
  lease integer DEFAULT 60
)
  RETURNS boolean
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
begin
  update "better_supabase"."workflow_runs" x set "dispatch_expires_at" = now() + make_interval(secs => greatest(coalesce(lease, 60), 1)), "updated_at" = now()
  where x."id" = run
    and x."status" = 'queued'
    and starts_with(x."external_id", 'pending:')
    and x."dispatch_expires_at" >= now();
  return found;
end;
$function$;

REVOKE ALL ON FUNCTION "api"."renew_workflow_run_dispatch"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."renew_workflow_run_dispatch"(uuid, integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."renew_workflow_run_dispatch"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."renew_workflow_run_dispatch"(uuid, integer) TO "service_role";
