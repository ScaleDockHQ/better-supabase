SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.complete_job (
  queue   text,
  job_id  bigint,
  attempt integer,
  outcome text    DEFAULT NULL::text,
  note    text    DEFAULT NULL::text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if complete_job.outcome is not null and complete_job.outcome <> 'skipped' then
    raise exception 'outcome must be skipped or null' using errcode = '22023', hint = 'QUEUE_OUTCOME_INVALID';
  end if;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.reportable_usage (
  max_rows     integer DEFAULT 500,
  meters       text[]  DEFAULT NULL::text[],
  tenants      uuid[]  DEFAULT NULL::uuid[],
  max_age_days integer DEFAULT 34
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  oldest date := current_date - greatest(coalesce(reportable_usage.max_age_days, 34), 0);
  report jsonb;
begin
  if reportable_usage.tenants is null then
    raise exception 'Without the entitlements customer source, pass the tenants to report' using errcode = '22023', hint = 'USAGE_TENANTS_REQUIRED';
  end if;
  with pending as materialized (
    select c."tenant_id" as tenant, c."meter" as meter
    from "better_supabase"."usage_counters" c
    where c."value" > c."reported_value"
      and c."day" >= oldest
  ),
  payer as materialized (
    select p.tenant, null::text as customer
    from (select distinct pending.tenant from pending) p
  ),
  eligible as materialized (
    select payer.tenant, payer.customer
    from payer
    where case
      when reportable_usage.tenants is null then payer.customer is not null
      else payer.tenant = any (reportable_usage.tenants)
    end
  ),
  c as materialized (
    select c.*, e.customer as stripe_customer
    from "better_supabase"."usage_counters" c
    join eligible e on e.tenant = c."tenant_id"
    where c."value" > c."reported_value"
      and c."day" >= oldest
      and (reportable_usage.meters is null or c."meter" = any (reportable_usage.meters))
    order by c."day"
    limit greatest(coalesce(reportable_usage.max_rows, 500), 0)
  ),
  billed as materialized (
    select b.tenant, better_supabase.tenant_entitlements(b.tenant)::text[] as entitled, better_supabase.tenant_plans(b.tenant)::text[] as plans
    from (select distinct c."tenant_id" as tenant from c) b
  ),
  quota as materialized (
    select distinct on (p.tenant, p.meter) p.tenant, p.meter, q."limit" as quota_limit, q."period" as period
    from (select distinct c."tenant_id" as tenant, c."meter" as meter from c) p
    join billed t on t.tenant = p.tenant
    join "better_supabase"."usage_quotas" q on q."meter" = p.meter
      and (q."tenant_id" = p.tenant or (q."tenant_id" is null and (q."plan" = '*' or q."plan" = any (t.entitled) or q."plan" = any (t.plans))))
    order by p.tenant, p.meter, (q."tenant_id" is not null) desc, q."limit" desc nulls first
  ),
  win as materialized (
    select d.tenant, d.period, d.day, "better_supabase"."usage_window_start"(d.tenant, d.period, d.day) as since
    from (
      select distinct c."tenant_id" as tenant, q.period, c."day" as day
      from c
      left join quota q on q.tenant = c."tenant_id" and q.meter = c."meter"
    ) d
  ),
  verdict as materialized (
    select p.tenant, p.meter,
      (reportable_usage.meters is null or p.meter = any (reportable_usage.meters)) as meter_ok,
      exists (select 1 from eligible e where e.tenant = p.tenant) as tenant_ok
    from pending p
  )
  select jsonb_build_object(
    'rows', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'organization_id', c."tenant_id",
        'meter', c."meter",
        'day', c."day",
        'value', c."value",
        'reported_value', c."reported_value",
        'customer', c.stripe_customer,
        'included', q.quota_limit,
        'unlimited', q.period is not null and q.quota_limit is null,
        'window_before', (
          select coalesce(sum(o."value"), 0)
          from "better_supabase"."usage_counters" o
          where o."tenant_id" = c."tenant_id" and o."meter" = c."meter"
            and o."day" < c."day"
            and o."day" >= w.since
        )
      ) order by c."day", c."meter"), '[]'::jsonb)
      from c
      left join quota q on q.tenant = c."tenant_id" and q.meter = c."meter"
      join win w on w.tenant = c."tenant_id" and w.period is not distinct from q.period and w.day = c."day"
    ),
    'skipped', (select count(*) from verdict v where not (v.meter_ok and v.tenant_ok)),
    'skippedMeters', (select coalesce(jsonb_agg(distinct v.meter), '[]'::jsonb) from verdict v where not v.meter_ok),
    'skippedTenants', (select count(distinct v.tenant) from verdict v where v.meter_ok and not v.tenant_ok),
    'expired', (
      select count(*) from "better_supabase"."usage_counters" c
      where c."value" > c."reported_value"
        and c."day" < oldest
    )
  )
  into report;
  return report;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.unreported_usage_scope (
  max_age_days integer DEFAULT 34
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  with pending as materialized (
    select c."tenant_id" as tenant, c."meter" as meter, c."day" as day
    from "better_supabase"."usage_counters" c
    where c."value" > c."reported_value"
      and c."day" >= current_date - greatest(coalesce(unreported_usage_scope.max_age_days, 34), 0)
  )
  select jsonb_build_object(
    'meters', (select coalesce(jsonb_agg(distinct p.meter), '[]'::jsonb) from pending p),
    'tenants', (
      select coalesce(jsonb_agg(t.tenant order by t.first, t.tenant), '[]'::jsonb)
      from (select p.tenant, min(p.day) as first from pending p group by p.tenant) t
    )
  )
$function$;
