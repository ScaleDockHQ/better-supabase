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
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "better_supabase"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$function$;

REVOKE ALL ON FUNCTION "api"."organization_deletions_of"(uuid[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."organization_deletions_of"(uuid[]) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."organization_deletions_of"(uuid[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."organization_deletions_of"(uuid[]) TO "authenticated", "service_role";
