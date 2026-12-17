-- The credit setters gain expected_version; the functions they replace came with the
-- credits block in this release, so no released client calls the old signatures.
-- squawk-ignore-file ban-drop-function
SET local check_function_bodies = off;
SET lock_timeout = '5s';

DROP FUNCTION "api"."set_credit_allowance"(uuid, text, numeric, text);

DROP FUNCTION "api"."set_credit_rate"(text, numeric, numeric, text, text);

DROP FUNCTION "api"."set_credit_threshold"(uuid, numeric);

DROP FUNCTION "better_supabase"."set_credit_allowance"(uuid, text, numeric, text);

DROP FUNCTION "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text);

DROP FUNCTION "better_supabase"."set_credit_threshold"(uuid, numeric);

ALTER TABLE "better_supabase"."credit_allowances"
  ADD COLUMN "updated_at" timestamp WITH time zone NOT NULL DEFAULT now();

CREATE OR REPLACE FUNCTION api.set_credit_allowance (
  tenant           uuid,
  plan             text,
  amount           numeric,
  period           text                     DEFAULT 'billing'::text,
  expected_version timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_credit_allowance"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION api.set_credit_rate (
  meter            text,
  credits          numeric,
  per              numeric                  DEFAULT 1,
  unit             text                     DEFAULT NULL::text,
  label            text                     DEFAULT NULL::text,
  expected_version timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_credit_rate"($1, $2, $3, $4, $5, $6) $function$;

CREATE OR REPLACE FUNCTION api.set_credit_threshold (
  tenant           uuid,
  threshold        numeric,
  expected_version timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_credit_threshold"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION better_supabase.list_credit_allowances (
  tenant uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."tenant_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_credit_allowance (
  tenant           uuid,
  plan             text,
  amount           numeric,
  period           text                     DEFAULT 'billing'::text,
  expected_version timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    perform "better_supabase".emit_event('credit_allowance.created', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.created',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'set a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    perform "better_supabase".emit_event('credit_allowance.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.updated',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'changed a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_credit_rate (
  meter            text,
  credits          numeric,
  per              numeric                  DEFAULT 1,
  unit             text                     DEFAULT NULL::text,
  label            text                     DEFAULT NULL::text,
  expected_version timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    perform "better_supabase".emit_event('credit_rate.created', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.created',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'set a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  else
    perform "better_supabase".emit_event('credit_rate.updated', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.updated',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'changed a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_credit_threshold (
  tenant           uuid,
  threshold        numeric,
  expected_version timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_accounts" x where x."tenant_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  perform "better_supabase".emit_event('credit_account.updated', jsonb_build_object('organizationId', set_credit_threshold.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = set_credit_threshold.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text), 'credit-accounts/' || set_credit_threshold.tenant::text, (set_credit_threshold.tenant)::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_account.updated',
    category => 'configuration',
    target_type => 'credit_account',
    record_id => set_credit_threshold.tenant::text,
    summary => 'changed the low-balance threshold',
    tenant => (set_credit_threshold.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', set_credit_threshold.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = set_credit_threshold.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text)
  );
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$function$;

CREATE TRIGGER bsb_updated_at
  BEFORE UPDATE ON better_supabase.credit_allowances
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.set_updated_at('updated_at');

REVOKE ALL ON FUNCTION "api"."set_credit_allowance"(uuid, text, numeric, text, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_credit_allowance"(uuid, text, numeric, text, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_credit_rate"(text, numeric, numeric, text, text, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_credit_rate"(text, numeric, numeric, text, text, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_credit_threshold"(uuid, numeric, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_credit_threshold"(uuid, numeric, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_credit_threshold"(uuid, numeric, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_credit_threshold"(uuid, numeric, timestamp WITH time zone) TO "authenticated", "service_role";
