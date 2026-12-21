SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.replace_billing_customer (
  tenant   uuid,
  previous text,
  customer text
)
  RETURNS text
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."replace_billing_customer"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION better_supabase.replace_billing_customer (
  tenant   uuid,
  previous text,
  customer text
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  update "better_supabase"."billing_customers" as b set "stripe_customer_id" = replace_billing_customer.customer
  where b."tenant_id" = replace_billing_customer.tenant
    and b."stripe_customer_id" = replace_billing_customer.previous;
  if found then
    perform "better_supabase".emit_event('billing.customer_linked', jsonb_build_object('organizationId', replace_billing_customer.tenant::text, 'customerId', replace_billing_customer.customer), 'organizations/' || replace_billing_customer.tenant::text, (replace_billing_customer.tenant)::text, 'billing.customer_linked:' || replace_billing_customer.tenant::text || ':' || replace_billing_customer.customer, 'better-supabase/billing');
  perform better_supabase.audit_event(
    event_type => 'billing.customer_linked',
    category => 'billing',
    target_type => 'billing_customer',
    record_id => replace_billing_customer.customer,
    tenant => (replace_billing_customer.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', replace_billing_customer.tenant::text, 'customerId', replace_billing_customer.customer),
    idempotency_key => 'billing.customer_linked:' || replace_billing_customer.tenant::text || ':' || replace_billing_customer.customer
  );
  end if;
  return (select b."stripe_customer_id" from "better_supabase"."billing_customers" b where b."tenant_id" = replace_billing_customer.tenant);
end;
$function$;

REVOKE ALL ON FUNCTION "api"."replace_billing_customer"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."replace_billing_customer"(uuid, text, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."replace_billing_customer"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."replace_billing_customer"(uuid, text, text) TO "service_role";
