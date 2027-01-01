SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_activities()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"activities","level":4,"operations":{"read":"activities.read","write":"activities.write","manage":"activities.manage","readRestricted":"activities.read_restricted"},"tables":[
  {"name":"better_supabase.activities","table":"\"better_supabase\".\"activities\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.activity_subjects","table":"\"better_supabase\".\"activity_subjects\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.activity_recordings","table":"\"better_supabase\".\"activity_recordings\"","tenant":"tenant_id"},
  {"name":"better_supabase.activity_transcript_segments","table":"\"better_supabase\".\"activity_transcript_segments\"","tenant":"tenant_id"},
  {"name":"better_supabase.activity_notes","table":"\"better_supabase\".\"activity_notes\"","tenant":"tenant_id"},
  {"name":"better_supabase.activity_note_actions","table":"\"better_supabase\".\"activity_note_actions\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_assets()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"assets","level":3,"operations":{"read":"assets.read","manage":"assets.manage","assign":"assets.assign"},"tables":[
  {"name":"better_supabase.asset_locations","table":"\"better_supabase\".\"asset_locations\"","tenant":"tenant_id"},
  {"name":"better_supabase.assets","table":"\"better_supabase\".\"assets\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.asset_assignments","table":"\"better_supabase\".\"asset_assignments\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_meter_readings","table":"\"better_supabase\".\"asset_meter_readings\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_due_checks","table":"\"better_supabase\".\"asset_due_checks\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_vehicles","table":"\"better_supabase\".\"asset_vehicles\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_vehicle_reports","table":"\"better_supabase\".\"asset_vehicle_reports\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.asset_identifiers","table":"\"better_supabase\".\"asset_identifiers\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_depreciations","table":"\"better_supabase\".\"asset_depreciations\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_bookings()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"bookings","level":3,"operations":{"manage":"bookings.manage","create":"bookings.create","read":"bookings.read"},"tables":[
  {"name":"better_supabase.booking_resources","table":"\"better_supabase\".\"booking_resources\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_availability","table":"\"better_supabase\".\"booking_availability\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_exceptions","table":"\"better_supabase\".\"booking_exceptions\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_services","table":"\"better_supabase\".\"booking_services\"","tenant":"tenant_id"},
  {"name":"better_supabase.bookings","table":"\"better_supabase\".\"bookings\"","user":"customer_id","tenant":"tenant_id"},
  {"name":"better_supabase.booking_series","table":"\"better_supabase\".\"booking_series\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_seats","table":"\"better_supabase\".\"booking_seats\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_resource_links","table":"\"better_supabase\".\"booking_resource_links\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_policies","table":"\"better_supabase\".\"booking_policies\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_charges","table":"\"better_supabase\".\"booking_charges\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_waitlist_entries","table":"\"better_supabase\".\"booking_waitlist_entries\"","user":"customer_id","tenant":"tenant_id"},
  {"name":"better_supabase.booking_pencils","table":"\"better_supabase\".\"booking_pencils\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.booking_loan_cars","table":"\"better_supabase\".\"booking_loan_cars\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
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
  {"name":"better_supabase.order_kitchen_stations","table":"\"better_supabase\".\"order_kitchen_stations\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_kitchen_routes","table":"\"better_supabase\".\"order_kitchen_routes\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_line_preparations","table":"\"better_supabase\".\"order_line_preparations\"","tenant":"tenant_id"}
]}'::jsonb
$function$;
