SET local check_function_bodies = off;

-- squawk-ignore ban-drop-function -- api.export_import_hashes_page gains trailing p_after_role text default null; the new signature is created below and existing 8-argument calls still resolve to it
DROP FUNCTION "api"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer);

-- squawk-ignore ban-drop-function -- better_supabase.export_import_hashes_page gains trailing p_after_role text default null; the new signature is created below and existing 8-argument calls still resolve to it
DROP FUNCTION "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer);

CREATE OR REPLACE FUNCTION api.export_import_hashes_page (
  p_tenant_id    uuid,
  p_source       text,
  p_entity       text    DEFAULT NULL::text,
  p_role         text    DEFAULT NULL::text,
  p_after_entity text    DEFAULT NULL::text,
  p_after_scope  text    DEFAULT NULL::text,
  p_after_key    text    DEFAULT NULL::text,
  p_limit        integer DEFAULT 1000,
  p_after_role   text    DEFAULT NULL::text
)
  RETURNS TABLE (
    entity       text,
    scope        text,
    external_key text,
    role         text,
    content_hash text,
    subject_type text,
    subject_id   text
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select * from "better_supabase"."export_import_hashes_page"($1, $2, $3, $4, $5, $6, $7, $8, $9) $function$;

CREATE OR REPLACE FUNCTION better_supabase.export_import_hashes_page (
  p_tenant_id    uuid,
  p_source       text,
  p_entity       text    DEFAULT NULL::text,
  p_role         text    DEFAULT NULL::text,
  p_after_entity text    DEFAULT NULL::text,
  p_after_scope  text    DEFAULT NULL::text,
  p_after_key    text    DEFAULT NULL::text,
  p_limit        integer DEFAULT 1000,
  p_after_role   text    DEFAULT NULL::text
)
  RETURNS TABLE (
    entity       text,
    scope        text,
    external_key text,
    role         text,
    content_hash text,
    subject_type text,
    subject_id   text
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select
    x."entity" as entity,
    x."scope" as scope,
    x."external_key" as external_key,
    x."role" as role,
    x."content_hash" as content_hash,
    x."subject_type" as subject_type,
    x."subject_id" as subject_id
  from "better_supabase"."import_records" x
  where x."tenant_id" = export_import_hashes_page.p_tenant_id
    and x."source" = export_import_hashes_page.p_source
    and (export_import_hashes_page.p_entity is null or x."entity" = export_import_hashes_page.p_entity)
    and (export_import_hashes_page.p_role is null or x."role" = export_import_hashes_page.p_role)
    and (
      export_import_hashes_page.p_after_entity is null
      or (
        export_import_hashes_page.p_after_role is not null
        and (x."entity", x."scope", x."external_key", x."role") > (
          export_import_hashes_page.p_after_entity,
          coalesce(export_import_hashes_page.p_after_scope, ''),
          coalesce(export_import_hashes_page.p_after_key, ''),
          export_import_hashes_page.p_after_role
        )
      )
      or (
        export_import_hashes_page.p_after_role is null
        and (x."entity", x."scope", x."external_key") > (
          export_import_hashes_page.p_after_entity,
          coalesce(export_import_hashes_page.p_after_scope, ''),
          coalesce(export_import_hashes_page.p_after_key, '')
        )
      )
    )
  order by x."entity", x."scope", x."external_key", x."role"
  limit least(greatest(coalesce(export_import_hashes_page.p_limit, 1000), 1), 10000)
$function$;

REVOKE ALL ON FUNCTION "api"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."export_import_hashes_page"(uuid, text, text, text, text, text, text, integer, text) TO "service_role";
