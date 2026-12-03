SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.organization_deletions_of (
  tenants uuid[]
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."organization_deletions_of"($1) $function$;

CREATE OR REPLACE FUNCTION better_supabase.organization_deletions_of (
  tenants uuid[]
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."purge_at"), '[]'::jsonb)
  from "better_supabase"."organization_deletions" x
  where x."tenant_id" = any(organization_deletions_of.tenants[1:1000])
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "public"."memberships" mm where mm."organization_id" = x."tenant_id" and mm."user_id" = auth.uid()))
$function$;

REVOKE ALL ON FUNCTION "api"."organization_deletions_of"(uuid[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."organization_deletions_of"(uuid[]) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."organization_deletions_of"(uuid[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."organization_deletions_of"(uuid[]) TO "authenticated", "service_role";
