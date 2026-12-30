SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_imports()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"imports","level":3,"operations":{"manage":"imports.manage"},"tables":[
  {"name":"better_supabase.import_runs","table":"\"better_supabase\".\"import_runs\"","user":"created_by","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.import_records","table":"\"better_supabase\".\"import_records\"","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.import_chunks","table":"\"better_supabase\".\"import_chunks\"","tenant":"tenant_id","export":false,"restore":false},
  {"name":"better_supabase.import_pulls","table":"\"better_supabase\".\"import_pulls\"","tenant":"tenant_id","restore":false,"omit":["claim"]},
  {"name":"better_supabase.import_mappings","table":"\"better_supabase\".\"import_mappings\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.import_refs","table":"\"better_supabase\".\"import_refs\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.import_run_issues","table":"\"better_supabase\".\"import_run_issues\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.import_dry_run_keys","table":"\"better_supabase\".\"import_dry_run_keys\"","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_orders()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"orders","level":4,"operations":{"manage":"orders.manage","read":"orders.read","prepare":"orders.prepare","overrideCredit":"orders.override_credit"},"tables":[
  {"name":"better_supabase.carts","table":"\"better_supabase\".\"carts\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.cart_lines","table":"\"better_supabase\".\"cart_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_shipping_rates","table":"\"better_supabase\".\"order_shipping_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.orders","table":"\"better_supabase\".\"orders\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_lines","table":"\"better_supabase\".\"order_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_payments","table":"\"better_supabase\".\"order_payments\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_fulfillments","table":"\"better_supabase\".\"order_fulfillments\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_fulfillment_lines","table":"\"better_supabase\".\"order_fulfillment_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_returns","table":"\"better_supabase\".\"order_returns\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_return_lines","table":"\"better_supabase\".\"order_return_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_refunds","table":"\"better_supabase\".\"order_refunds\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_kitchen_stations","table":"\"better_supabase\".\"order_kitchen_stations\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_organizations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"organizations","level":3,"operations":{"update":"organization.update","delete":"organization.delete","listMembers":"members.read","removeMember":"members.remove","suspendMember":"members.remove","updateRole":"members.update_role","transferOwnership":"organization.transfer_ownership"},"tables":[
  {"name":"better_supabase.organization_profiles","table":"\"better_supabase\".\"organization_profiles\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.organization_payment_accounts","table":"\"better_supabase\".\"organization_payment_accounts\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_share_links()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"share-links","level":3,"operations":{"create":"share_links.create","read":"share_links.read"},"tables":[
  {"name":"better_supabase.share_links","table":"\"better_supabase\".\"share_links\"","user":"created_by","tenant":"tenant_id","restore":false,"omit":["token_hash","password_hash"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.subject_views","table":"\"better_supabase\".\"subject_views\"","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;
