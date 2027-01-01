SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_share_links()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"share-links","level":3,"operations":{"create":"share_links.create","read":"share_links.read"},"tables":[
  {"name":"better_supabase.share_links","table":"\"better_supabase\".\"share_links\"","user":"created_by","tenant":"tenant_id","restore":false,"omit":["token_hash","password_hash"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.subject_views","table":"\"better_supabase\".\"subject_views\"","tenant":"tenant_id","restore":false,"omit":["viewer"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;
