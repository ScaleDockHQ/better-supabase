SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.change_subscription_quantity (
  subscription_id uuid,
  new_quantity    numeric,
  on_date         date    DEFAULT CURRENT_DATE,
  prorate         boolean DEFAULT true
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."change_subscription_quantity"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.decide_coverage (
  tenant         uuid,
  work_line_type text,
  work_line_id   uuid,
  coverage_id    uuid,
  payer_type     text,
  payer_id       text,
  amount         numeric,
  currency       text    DEFAULT 'EUR'::text
)
  RETURNS uuid
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."decide_coverage"($1, $2, $3, $4, $5, $6, $7, $8) $function$;

CREATE OR REPLACE FUNCTION api.redecide_coverage (
  decision       uuid,
  reason         text,
  new_payer_type text    DEFAULT NULL::text,
  new_payer_id   text    DEFAULT NULL::text,
  new_amount     numeric DEFAULT NULL::numeric
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."redecide_coverage"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION better_supabase.change_subscription_quantity (
  subscription_id uuid,
  new_quantity    numeric,
  on_date         date    DEFAULT CURRENT_DATE,
  prorate         boolean DEFAULT true
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  _row "better_supabase"."subscriptions"%rowtype;
  _prev numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into _row from "better_supabase"."subscriptions" where id = subscription_id;
  if not found then
    raise exception 'Subscription not found' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'subscriptions.read'), false)) then
    raise exception 'Subscription not found' using errcode = 'P0002', hint = 'SUBSCRIPTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'subscriptions.manage'), false)) then
    raise exception 'not allowed to manage subscriptions' using errcode = '42501', hint = 'SUBSCRIPTION_FORBIDDEN';
  end if;
  _prev := _row.quantity;
  update "better_supabase"."subscriptions" set quantity = new_quantity, updated_at = now() where id = subscription_id;
  return jsonb_build_object(
    'id', subscription_id,
    'previousQuantity', _prev,
    'quantity', new_quantity,
    'onDate', on_date,
    'prorate', prorate
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.decide_coverage (
  tenant         uuid,
  work_line_type text,
  work_line_id   uuid,
  coverage_id    uuid,
  payer_type     text,
  payer_id       text,
  amount         numeric,
  currency       text    DEFAULT 'EUR'::text
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  _id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', decide_coverage.tenant, 'contracts.manage'), false)) then
    raise exception 'not allowed to decide coverage' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  insert into "better_supabase"."coverage_decisions" (
    "tenant_id", work_line_type, work_line_id, coverage_id,
    payer_type, payer_id, amount, currency
  ) values (
    tenant, work_line_type, work_line_id, coverage_id,
    payer_type, payer_id, amount, coalesce(currency, 'EUR')
  )
  returning id into _id;
  return _id;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.redecide_coverage (
  decision       uuid,
  reason         text,
  new_payer_type text    DEFAULT NULL::text,
  new_payer_id   text    DEFAULT NULL::text,
  new_amount     numeric DEFAULT NULL::numeric
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  _row "better_supabase"."coverage_decisions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into _row from "better_supabase"."coverage_decisions" where id = decision;
  if not found then
    raise exception 'Coverage decision not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'contracts.read'), false)) then
    raise exception 'Coverage decision not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', _row."tenant_id", 'contracts.manage'), false)) then
    raise exception 'not allowed to redecide coverage' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  update "better_supabase"."coverage_decisions"
  set
    payer_type = coalesce(new_payer_type, payer_type),
    payer_id = coalesce(new_payer_id, payer_id),
    amount = coalesce(new_amount, amount),
    overridden_by = auth.uid(),
    override_reason = reason,
    decided_at = now()
  where id = decision
  returning * into _row;
  return to_jsonb(_row);
end;
$function$;

REVOKE ALL ON FUNCTION "api"."change_subscription_quantity"(uuid, numeric, date, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."change_subscription_quantity"(uuid, numeric, date, boolean) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."redecide_coverage"(uuid, text, text, text, numeric) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."redecide_coverage"(uuid, text, text, text, numeric) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."change_subscription_quantity"(uuid, numeric, date, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."change_subscription_quantity"(uuid, numeric, date, boolean) FROM "authenticated";

GRANT EXECUTE ON FUNCTION "better_supabase"."change_subscription_quantity"(uuid, numeric, date, boolean) TO "authenticated";

REVOKE ALL ON FUNCTION "better_supabase"."change_subscription_quantity"(uuid, numeric, date, boolean) FROM "service_role";

GRANT EXECUTE ON FUNCTION "better_supabase"."change_subscription_quantity"(uuid, numeric, date, boolean) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) FROM "authenticated";

GRANT EXECUTE ON FUNCTION "better_supabase"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) TO "authenticated";

REVOKE ALL ON FUNCTION "better_supabase"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) FROM "service_role";

GRANT EXECUTE ON FUNCTION "better_supabase"."decide_coverage"(uuid, text, uuid, uuid, text, text, numeric, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."redecide_coverage"(uuid, text, text, text, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."redecide_coverage"(uuid, text, text, text, numeric) FROM "authenticated";

GRANT EXECUTE ON FUNCTION "better_supabase"."redecide_coverage"(uuid, text, text, text, numeric) TO "authenticated";

REVOKE ALL ON FUNCTION "better_supabase"."redecide_coverage"(uuid, text, text, text, numeric) FROM "service_role";

GRANT EXECUTE ON FUNCTION "better_supabase"."redecide_coverage"(uuid, text, text, text, numeric) TO "service_role";
