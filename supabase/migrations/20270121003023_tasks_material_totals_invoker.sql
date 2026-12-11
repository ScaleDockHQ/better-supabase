SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.maintenance_request_material_totals (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'lines', count(y."id"),
    'amount', coalesce(sum(round(y."quantity" * y."unit_amount")), 0)::bigint,
    'tax', coalesce(sum(round(round(y."quantity" * y."unit_amount") * coalesce(y."tax_rate_bps", 0) / 10000.0)), 0)::bigint,
    'cost', coalesce(sum(round(y."quantity" * y."unit_cost")), 0)::bigint,
    'unbilledAmount', coalesce(sum(round(y."quantity" * y."unit_amount")) filter (where y."billable" and y."invoiced_at" is null), 0)::bigint
  )
  from "better_supabase"."maintenance_requests" x
  left join "better_supabase"."maintenance_request_material_lines" y on y."maintenance_request_id" = x."id"
  where x."id" = maintenance_request_material_totals.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'facilities.read'), false))
  having count(x."id") > 0
$function$;

CREATE OR REPLACE FUNCTION better_supabase.work_item_material_totals (
  task uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object(
    'lines', count(y."id"),
    'amount', coalesce(sum(round(y."quantity" * y."unit_amount")), 0)::bigint,
    'tax', coalesce(sum(round(round(y."quantity" * y."unit_amount") * coalesce(y."tax_rate_bps", 0) / 10000.0)), 0)::bigint,
    'cost', coalesce(sum(round(y."quantity" * y."unit_cost")), 0)::bigint,
    'unbilledAmount', coalesce(sum(round(y."quantity" * y."unit_amount")) filter (where y."billable" and y."invoiced_at" is null), 0)::bigint
  )
  from "better_supabase"."work_items" x
  left join "better_supabase"."work_item_material_lines" y on y."work_item_id" = x."id"
  where x."id" = work_item_material_totals.task and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'tasks.read'), false))
  having count(x."id") > 0
$function$;
