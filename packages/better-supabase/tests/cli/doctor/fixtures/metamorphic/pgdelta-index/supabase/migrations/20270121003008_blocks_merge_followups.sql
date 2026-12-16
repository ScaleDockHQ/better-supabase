SET local check_function_bodies = off;

-- The foreign key index at the end locks an existing table; don't queue behind a long query.
set lock_timeout = '5s';

CREATE OR REPLACE FUNCTION better_supabase.allocation_rule_count (
  tenant uuid
)
  RETURNS bigint
  LANGUAGE sql
  STABLE
  SECURITY INVOKER
  SET search_path TO ''
  AS $function$
  select count(*) from better_supabase.accounting_allocation_rules r where r.tenant_id = allocation_rule_count.tenant
$function$;

ALTER TABLE better_supabase.accounting_allocation_rules ADD COLUMN dimension_id uuid;

CREATE INDEX accounting_allocation_rules_dimension_idx ON better_supabase.accounting_allocation_rules USING btree (dimension_id);
