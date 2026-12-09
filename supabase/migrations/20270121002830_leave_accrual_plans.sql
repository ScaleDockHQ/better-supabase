SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.accrue_leave_plan (
  tenant  uuid,
  type_id uuid,
  plan    jsonb,
  members jsonb,
  as_of   date  DEFAULT CURRENT_DATE
)
  RETURNS integer
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."accrue_leave_plan"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION better_supabase.accrue_leave_plan (
  tenant  uuid,
  type_id uuid,
  plan    jsonb,
  members jsonb,
  as_of   date  DEFAULT CURRENT_DATE
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_type "better_supabase"."leave_types"%rowtype;
  v_member jsonb;
  v_levels jsonb;
  v_level jsonb;
  v_id uuid;
  v_start date;
  v_elapsed integer;
  v_step integer;
  v_due date;
  v_amount numeric;
  v_cap numeric;
  v_balance numeric;
  v_period integer;
  v_key text;
  v_expiry date;
  v_carried numeric;
  v_unused numeric;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', accrue_leave_plan.tenant, 'leave.manage'), false)) then
    raise exception 'not allowed to accrue leave' using errcode = '42501', hint = 'LEAVE_FORBIDDEN';
  end if;
  select * into v_type from "better_supabase"."leave_types" t where t."id" = accrue_leave_plan.type_id and t."tenant_id" = accrue_leave_plan.tenant;
  if not found then
    raise exception 'leave type not found' using errcode = 'P0002', hint = 'LEAVE_TYPE_NOT_FOUND';
  end if;
  v_levels := accrue_leave_plan.plan -> 'levels';
  if jsonb_typeof(v_levels) is distinct from 'array' or jsonb_array_length(v_levels) = 0
    or jsonb_typeof(accrue_leave_plan.members) is distinct from 'array'
    or accrue_leave_plan.as_of is null then
    raise exception 'name a plan with levels, the members and a date' using errcode = '22023', hint = 'LEAVE_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(v_levels) l
    where jsonb_typeof(l.value) is distinct from 'object'
      or coalesce(l.value ->> 'startAfterMonths', '') !~ '^[0-9]{1,4}$'
      or coalesce(l.value ->> 'amount', '') !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'
      or coalesce((l.value ->> 'amount')::numeric, 0) <= 0
      or coalesce(l.value ->> 'frequency', '') not in ('monthly', 'yearly')
      or (l.value ->> 'balanceCap' is not null and l.value ->> 'balanceCap' !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$')
      or (l.value ->> 'carryoverCap' is not null and l.value ->> 'carryoverCap' !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$'))
    or not exists (select 1 from jsonb_array_elements(v_levels) l where (l.value ->> 'startAfterMonths')::integer = 0) then
    raise exception 'every level needs startAfterMonths, a positive amount and a frequency of monthly or yearly, and one level must start at 0' using errcode = '22023', hint = 'LEAVE_INVALID';
  end if;
  if accrue_leave_plan.plan ->> 'carryoverExpires' is not null then
    begin
      v_expiry := make_date(extract(year from accrue_leave_plan.as_of)::integer,
        substr(accrue_leave_plan.plan ->> 'carryoverExpires', 1, 2)::integer, substr(accrue_leave_plan.plan ->> 'carryoverExpires', 4, 2)::integer);
      if accrue_leave_plan.plan ->> 'carryoverExpires' !~ '^[0-9]{2}-[0-9]{2}$' then
        raise exception using errcode = '22008';
      end if;
    exception when others then
      raise exception 'carryoverExpires is a month and day such as 07-01' using errcode = '22023', hint = 'LEAVE_INVALID';
    end;
  end if;
  for v_member in select m.value from jsonb_array_elements(accrue_leave_plan.members) m loop
    v_id := (v_member ->> 'id')::uuid;
    v_start := (v_member ->> 'startDate')::date;
    if v_id is null or v_start is null then
      raise exception 'every member needs an id and a startDate' using errcode = '22023', hint = 'LEAVE_INVALID';
    end if;
    v_elapsed := 0;
    loop
      select l.value into v_level from jsonb_array_elements(v_levels) l
      where (l.value ->> 'startAfterMonths')::integer <= v_elapsed
      order by (l.value ->> 'startAfterMonths')::integer desc limit 1;
      v_step := case when v_level ->> 'frequency' = 'yearly' then 12 else 1 end;
      v_due := (v_start + make_interval(months => v_elapsed))::date;
      exit when v_due > accrue_leave_plan.as_of or v_elapsed > 1200;
      v_key := 'plan:' || v_elapsed::text;
      v_period := extract(year from v_due)::integer;
      if not "better_supabase"."leave_posted"(accrue_leave_plan.tenant, v_id, v_type."id", v_key) then
        v_amount := (v_level ->> 'amount')::numeric;
        v_cap := (v_level ->> 'balanceCap')::numeric;
        if v_cap is not null then
          select coalesce(sum(y."amount"), 0)::numeric / 100 into v_balance
          from "better_supabase"."ledger_entries" y
    join "better_supabase"."ledger_accounts" x on x."id" = y."account_id" and x."managed_by" = 'leave' and x."kind" = 'leave'
    join "better_supabase"."ledger_transactions" r on r."id" = y."transaction_id"
          where x."tenant_id" = accrue_leave_plan.tenant and x."code" = 'leave:' || v_type."id"::text || ':' || v_id::text || ':' || v_period::text;
          v_amount := least(v_amount, greatest(0, v_cap - v_balance));
        end if;
        if v_amount > 0 then
          perform "better_supabase"."leave_post"(accrue_leave_plan.tenant, v_id, v_type."id", 'accrual', v_amount, v_period, null, null, v_key);
          v_count := v_count + 1;
        end if;
      end if;
      v_elapsed := v_elapsed + v_step;
    end loop;
    if v_expiry is not null and accrue_leave_plan.as_of >= v_expiry
      and not "better_supabase"."leave_posted"(accrue_leave_plan.tenant, v_id, v_type."id", 'plan-expiry:' || extract(year from v_expiry)::text) then
      v_period := extract(year from v_expiry)::integer;
      v_elapsed := greatest(0, (extract(year from age(v_expiry, v_start)) * 12 + extract(month from age(v_expiry, v_start)))::integer);
      select l.value into v_level from jsonb_array_elements(v_levels) l
      where (l.value ->> 'startAfterMonths')::integer <= v_elapsed
      order by (l.value ->> 'startAfterMonths')::integer desc limit 1;
      v_cap := coalesce((v_level ->> 'carryoverCap')::numeric, 0);
      select coalesce(sum(y."amount") filter (where r."kind" in ('leave.carryover', 'leave.taken')), 0)::numeric / 100,
        coalesce(sum(y."amount"), 0)::numeric / 100
      into v_carried, v_balance
      from "better_supabase"."ledger_entries" y
    join "better_supabase"."ledger_accounts" x on x."id" = y."account_id" and x."managed_by" = 'leave' and x."kind" = 'leave'
    join "better_supabase"."ledger_transactions" r on r."id" = y."transaction_id"
      where x."tenant_id" = accrue_leave_plan.tenant and x."code" = 'leave:' || v_type."id"::text || ':' || v_id::text || ':' || v_period::text;
      -- Carried days plus taken days (negative): what is left of the carryover.
      v_unused := least(greatest(0, v_carried), v_balance) - v_cap;
      if v_unused > 0 and v_level ->> 'carryoverCap' is not null then
        perform "better_supabase"."leave_post"(accrue_leave_plan.tenant, v_id, v_type."id", 'expiry', -v_unused, v_period, null, null,
          'plan-expiry:' || v_period::text);
        v_count := v_count + 1;
      end if;
    end if;
  end loop;
  return v_count;
end;
$function$;

REVOKE ALL ON FUNCTION "api"."accrue_leave_plan"(uuid, uuid, jsonb, jsonb, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."accrue_leave_plan"(uuid, uuid, jsonb, jsonb, date) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."accrue_leave_plan"(uuid, uuid, jsonb, jsonb, date) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."accrue_leave_plan"(uuid, uuid, jsonb, jsonb, date) TO "authenticated", "service_role";
