SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.settle_usage_lease (
  lease_id        uuid,
  actual_quantity bigint DEFAULT NULL::bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."usage_leases"%rowtype;
  v_now timestamptz;
  v_charge bigint;
  v_status text;
  v_recorded jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the service role may settle usage leases' using errcode = '42501', hint = 'USAGE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."usage_leases" x where x."id" = settle_usage_lease.lease_id for update;
  if not found then
    raise exception 'Usage lease not found' using errcode = 'P0002', hint = 'USAGE_LEASE_NOT_FOUND';
  end if;
  if v_row."status" <> 'open' then
    return jsonb_build_object(
      'id', v_row."id",
      'organization_id', v_row."tenant_id",
      'meter', v_row."meter",
      'idempotency_key', v_row."idempotency_key",
      'cap_quantity', v_row."cap_quantity",
      'status', v_row."status",
      'settled_quantity', v_row."settled_quantity",
      'started_at', v_row."started_at",
      'expires_at', v_row."expires_at",
      'settled_at', v_row."settled_at",
      'settled', false
    );
  end if;
  v_now := now();
  if v_now >= v_row."expires_at" then
    v_charge := v_row."cap_quantity";
    v_status := 'expired';
  else
    if settle_usage_lease.actual_quantity is null or settle_usage_lease.actual_quantity < 0 or settle_usage_lease.actual_quantity > v_row."cap_quantity" then
      raise exception 'actual_quantity must be between 0 and cap_quantity' using errcode = '22023', hint = 'USAGE_LEASE_QUANTITY';
    end if;
    v_charge := settle_usage_lease.actual_quantity;
    v_status := 'settled';
  end if;
  v_recorded := "better_supabase"."record_usage"(
    v_row."tenant_id",
    v_row."meter",
    v_charge,
    'lease:' || v_row."id"::text,
    v_row."source",
    v_row."metadata" || jsonb_build_object('lease_id', v_row."id", 'lease_status', v_status),
    v_row."actor_id"
  );
  update "better_supabase"."usage_leases" x set
    "status" = v_status,
    "settled_quantity" = v_charge,
    "settled_at" = v_now
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object(
    'id', v_row."id",
    'organization_id', v_row."tenant_id",
    'meter', v_row."meter",
    'idempotency_key', v_row."idempotency_key",
    'cap_quantity', v_row."cap_quantity",
    'status', v_row."status",
    'settled_quantity', v_row."settled_quantity",
    'started_at', v_row."started_at",
    'expires_at', v_row."expires_at",
    'settled_at', v_row."settled_at",
    'settled', true,
    'recorded', (v_recorded ->> 'recorded')::boolean,
    'used', v_recorded -> 'used',
    'today', v_recorded -> 'today'
  );
end;
$function$;
