SET local check_function_bodies = off;

-- The foreign key indexes at the end lock existing tables; don't queue behind a long query.
set lock_timeout = '5s';

CREATE OR REPLACE FUNCTION better_supabase.approval_eligible_ids_in (
  tenants uuid[]  DEFAULT NULL::uuid[],
  outside boolean DEFAULT false
)
  RETURNS SETOF uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenants uuid[] := coalesce(approval_eligible_ids_in.tenants, array(select better_supabase.member_organization_ids()));
begin
  if coalesce(approval_eligible_ids_in.outside, false) then
    return query
    with base as (
    select r.*, (select auth.uid()) as bsb_me from "better_supabase"."approval_requests" r
    where r."status" = 'pending' and (select auth.uid()) is not null
      and (r."tenant_id" is null or r."tenant_id" <> all (v_tenants))
  ),
  q as (
    select b.*, b."policy" -> 'steps' -> b."step" as bsb_step from base b
  ),
  needs as materialized (
    select distinct q."tenant_id" as t, s.ap ->> 'permission' as p
    from q, lateral (values ((q.bsb_step -> 'approvers'), (case when coalesce((q.bsb_step ->> 'escalated')::boolean, false) then (q.bsb_step -> 'escalateTo') end))) as s(ap)
    where s.ap ->> 'permission' is not null
  ),
  granted as materialized (
    select g.t, k.p from (select distinct n.p from needs n where n.t is not null) k
    cross join lateral better_supabase.tenant_ids_with(k.p) as g(t)
  )
  select q."id" from q
  where not exists (select 1 from "better_supabase"."approval_decisions" x where x."request_id" = q."id" and x."step" = q."step" and x."approver" = q.bsb_me)
    and not (coalesce(q."policy" -> 'excludedUserIds', '[]'::jsonb) ? q.bsb_me::text)
    and ((q.bsb_me = q."requested_by" and q."policy" ->> 'mode' = 'confirm')
      or ((q.bsb_me is distinct from q."requested_by" or coalesce((q."policy" ->> 'selfApproval')::boolean, false))
        and (case when q."subject_type" = 'support_request' then ("better_supabase"."support_request_approvable"(q."subject_id"::uuid))
          when q."subject_type" = 'ai_tool_approval' then ("better_supabase"."ai_tool_approval_approvable"(q."subject_id"))
          else ((((coalesce((q.bsb_step -> 'approvers') -> 'users', '[]'::jsonb) ? q.bsb_me::text)
    or ((q.bsb_step -> 'approvers') ->> 'permission' is not null and exists (select 1 from granted g where g.t is not distinct from q."tenant_id" and g.p = (q.bsb_step -> 'approvers') ->> 'permission'))
    or ((q.bsb_step -> 'approvers') ->> 'role' is not null and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me and mm."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = ((q.bsb_step -> 'approvers') ->> 'role')::text or r."key" = ((q.bsb_step -> 'approvers') ->> 'role')::text) order by (r."id"::text = ((q.bsb_step -> 'approvers') ->> 'role')::text) desc limit 1)
    ))
    or ((q.bsb_step -> 'approvers') ->> 'team' is not null and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = (q.bsb_step -> 'approvers') ->> 'team' and tm."user_id" = q.bsb_me))
    or (coalesce(((q.bsb_step -> 'approvers') ->> 'manager')::boolean, false) and (coalesce((select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = q."tenant_id" and (case when (q."policy" ->> 'managerOf') is not null then me."id" = better_supabase.try_column_type((q."policy" ->> 'managerOf'), (null::"better_supabase"."employees")."id") else me."user_id" = q."requested_by" end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1) = q.bsb_me, false) and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me
    ))))
    or (coalesce((q.bsb_step ->> 'escalated')::boolean, false) and ((coalesce((q.bsb_step -> 'escalateTo') -> 'users', '[]'::jsonb) ? q.bsb_me::text)
    or ((q.bsb_step -> 'escalateTo') ->> 'permission' is not null and exists (select 1 from granted g where g.t is not distinct from q."tenant_id" and g.p = (q.bsb_step -> 'escalateTo') ->> 'permission'))
    or ((q.bsb_step -> 'escalateTo') ->> 'role' is not null and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me and mm."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = ((q.bsb_step -> 'escalateTo') ->> 'role')::text or r."key" = ((q.bsb_step -> 'escalateTo') ->> 'role')::text) order by (r."id"::text = ((q.bsb_step -> 'escalateTo') ->> 'role')::text) desc limit 1)
    ))
    or ((q.bsb_step -> 'escalateTo') ->> 'team' is not null and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = (q.bsb_step -> 'escalateTo') ->> 'team' and tm."user_id" = q.bsb_me))
    or (coalesce(((q.bsb_step -> 'escalateTo') ->> 'manager')::boolean, false) and (coalesce((select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = q."tenant_id" and (case when (q."policy" ->> 'managerOf') is not null then me."id" = better_supabase.try_column_type((q."policy" ->> 'managerOf'), (null::"better_supabase"."employees")."id") else me."user_id" = q."requested_by" end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1) = q.bsb_me, false) and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me
    )))))
    or exists (select 1 from "better_supabase"."approval_decisions" x where x."request_id" = q."id" and x."step" = q."step" and x."decision" = 'delegated' and x."delegate_to" = q.bsb_me))) end)));
  else
    return query
    with base as (
    select r.*, (select auth.uid()) as bsb_me from "better_supabase"."approval_requests" r
    where r."status" = 'pending' and (select auth.uid()) is not null
      and r."tenant_id" = any (v_tenants)
  ),
  q as (
    select b.*, b."policy" -> 'steps' -> b."step" as bsb_step from base b
  ),
  needs as materialized (
    select distinct q."tenant_id" as t, s.ap ->> 'permission' as p
    from q, lateral (values ((q.bsb_step -> 'approvers'), (case when coalesce((q.bsb_step ->> 'escalated')::boolean, false) then (q.bsb_step -> 'escalateTo') end))) as s(ap)
    where s.ap ->> 'permission' is not null
  ),
  granted as materialized (
    select g.t, k.p from (select distinct n.p from needs n where n.t is not null) k
    cross join lateral better_supabase.tenant_ids_with(k.p) as g(t)
  )
  select q."id" from q
  where not exists (select 1 from "better_supabase"."approval_decisions" x where x."request_id" = q."id" and x."step" = q."step" and x."approver" = q.bsb_me)
    and not (coalesce(q."policy" -> 'excludedUserIds', '[]'::jsonb) ? q.bsb_me::text)
    and ((q.bsb_me = q."requested_by" and q."policy" ->> 'mode' = 'confirm')
      or ((q.bsb_me is distinct from q."requested_by" or coalesce((q."policy" ->> 'selfApproval')::boolean, false))
        and (case when q."subject_type" = 'support_request' then ("better_supabase"."support_request_approvable"(q."subject_id"::uuid))
          when q."subject_type" = 'ai_tool_approval' then ("better_supabase"."ai_tool_approval_approvable"(q."subject_id"))
          else ((((coalesce((q.bsb_step -> 'approvers') -> 'users', '[]'::jsonb) ? q.bsb_me::text)
    or ((q.bsb_step -> 'approvers') ->> 'permission' is not null and exists (select 1 from granted g where g.t is not distinct from q."tenant_id" and g.p = (q.bsb_step -> 'approvers') ->> 'permission'))
    or ((q.bsb_step -> 'approvers') ->> 'role' is not null and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me and mm."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = ((q.bsb_step -> 'approvers') ->> 'role')::text or r."key" = ((q.bsb_step -> 'approvers') ->> 'role')::text) order by (r."id"::text = ((q.bsb_step -> 'approvers') ->> 'role')::text) desc limit 1)
    ))
    or ((q.bsb_step -> 'approvers') ->> 'team' is not null and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = (q.bsb_step -> 'approvers') ->> 'team' and tm."user_id" = q.bsb_me))
    or (coalesce(((q.bsb_step -> 'approvers') ->> 'manager')::boolean, false) and (coalesce((select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = q."tenant_id" and (case when (q."policy" ->> 'managerOf') is not null then me."id" = better_supabase.try_column_type((q."policy" ->> 'managerOf'), (null::"better_supabase"."employees")."id") else me."user_id" = q."requested_by" end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1) = q.bsb_me, false) and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me
    ))))
    or (coalesce((q.bsb_step ->> 'escalated')::boolean, false) and ((coalesce((q.bsb_step -> 'escalateTo') -> 'users', '[]'::jsonb) ? q.bsb_me::text)
    or ((q.bsb_step -> 'escalateTo') ->> 'permission' is not null and exists (select 1 from granted g where g.t is not distinct from q."tenant_id" and g.p = (q.bsb_step -> 'escalateTo') ->> 'permission'))
    or ((q.bsb_step -> 'escalateTo') ->> 'role' is not null and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me and mm."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = ((q.bsb_step -> 'escalateTo') ->> 'role')::text or r."key" = ((q.bsb_step -> 'escalateTo') ->> 'role')::text) order by (r."id"::text = ((q.bsb_step -> 'escalateTo') ->> 'role')::text) desc limit 1)
    ))
    or ((q.bsb_step -> 'escalateTo') ->> 'team' is not null and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = (q.bsb_step -> 'escalateTo') ->> 'team' and tm."user_id" = q.bsb_me))
    or (coalesce(((q.bsb_step -> 'escalateTo') ->> 'manager')::boolean, false) and (coalesce((select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = q."tenant_id" and (case when (q."policy" ->> 'managerOf') is not null then me."id" = better_supabase.try_column_type((q."policy" ->> 'managerOf'), (null::"better_supabase"."employees")."id") else me."user_id" = q."requested_by" end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1) = q.bsb_me, false) and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = q."tenant_id" and mm."user_id" = q.bsb_me
    )))))
    or exists (select 1 from "better_supabase"."approval_decisions" x where x."request_id" = q."id" and x."step" = q."step" and x."decision" = 'delegated' and x."delegate_to" = q.bsb_me))) end)));
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.approval_fact (
  tenant    uuid,
  kind      text,
  value     text,
  requester uuid DEFAULT NULL::uuid
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_me uuid := auth.uid();
  v_key text := 'approvals.f' || md5(format('%s|%s|%s|%s|%s', v_me, approval_fact.tenant, approval_fact.kind, approval_fact.value, approval_fact.requester));
  v_stamp text := statement_timestamp()::text || '/' || coalesce(better_supabase.memo_get('approvals.gen'), '0');
  v_hit text := better_supabase.memo_slot_get(v_key);
  v_result boolean;
begin
  if v_hit is not null and split_part(v_hit, '|', 1) = v_stamp then
    return split_part(v_hit, '|', 2) = 't';
  end if;
  v_result := coalesce(case approval_fact.kind
    when 'role' then exists (
      select 1 from "public"."memberships" m
      where m."organization_id" = approval_fact.tenant and m."user_id" = v_me and m."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = (approval_fact.value)::text or r."key" = (approval_fact.value)::text) order by (r."id"::text = (approval_fact.value)::text) desc limit 1)
    )
    when 'team' then exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = approval_fact.value and tm."user_id" = v_me)
    when 'manager' then (coalesce((select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = approval_fact.tenant and (case when approval_fact.value is not null then me."id" = better_supabase.try_column_type(approval_fact.value, (null::"better_supabase"."employees")."id") else me."user_id" = approval_fact.requester end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1) = v_me, false) and exists (
      select 1 from "public"."memberships" mm
      where mm."organization_id" = approval_fact.tenant and mm."user_id" = v_me
    ))
    else false
  end, false);
  perform better_supabase.memo_slot_set(v_key, v_stamp || '|' || case when v_result then 't' else 'f' end);
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.approval_notify (
  request_id uuid,
  kind       text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_req "better_supabase"."approval_requests"%rowtype;
  v_approvers jsonb;
  v_permission text;
  v_recipients uuid[] := '{}';
  v_claims text;
  v_note jsonb;
  v_hook regprocedure;
  v_extra jsonb;
begin
  select * into v_req from "better_supabase"."approval_requests" r where r."id" = approval_notify.request_id;
  if not found then
    return;
  end if;
  if approval_notify.kind in ('approved', 'rejected', 'expired') then
    v_recipients := array_remove(array[v_req."requested_by"], null);
    v_permission := null;
  else
    v_approvers := v_req."policy" -> 'steps' -> v_req."step" -> case when approval_notify.kind = 'escalated' then 'escalateTo' else 'approvers' end;
    v_permission := v_approvers ->> 'permission';
    v_recipients := array(
      select x::uuid from jsonb_array_elements_text(coalesce(v_approvers -> 'users', '[]'::jsonb)) x
      union
      select m."user_id" from "public"."memberships" m
      where m."organization_id" = v_req."tenant_id" and m."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = (v_approvers ->> 'role')::text or r."key" = (v_approvers ->> 'role')::text) order by (r."id"::text = (v_approvers ->> 'role')::text) desc limit 1)
      union
      select tm."user_id" from "better_supabase"."team_members" tm
      where tm."team_id"::text = v_approvers ->> 'team'
      union
      select (select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = v_req."tenant_id" and (case when (v_req."policy" ->> 'managerOf') is not null then me."id" = better_supabase.try_column_type((v_req."policy" ->> 'managerOf'), (null::"better_supabase"."employees")."id") else me."user_id" = v_req."requested_by" end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1) where coalesce((v_approvers ->> 'manager')::boolean, false)
      union
      select x."delegate_to" from "better_supabase"."approval_decisions" x
      where x."request_id" = v_req."id" and x."step" = v_req."step" and x."decision" = 'delegated'
    );
    if approval_notify.kind = 'delegated' then
      v_recipients := array(
        select x."delegate_to" from "better_supabase"."approval_decisions" x
        where x."request_id" = v_req."id" and x."step" = v_req."step" and x."decision" = 'delegated'
        order by x."created_at" desc limit 1
      );
      v_permission := null;
    end if;
    -- Approvers who already decided this step aren't asked again.
    v_recipients := array(
      select u from unnest(v_recipients) u
      where not exists (
        select 1 from "better_supabase"."approval_decisions" x
        where x."request_id" = v_req."id" and x."step" = v_req."step" and x."approver" = u
      )
    );
  end if;
  if cardinality(v_recipients) = 0 and v_permission is null then
    return;
  end if;
  v_note := jsonb_build_object(
      'type', 'approval.' || approval_notify.kind,
      'tenant', v_req."tenant_id",
      'actor', coalesce(auth.uid(), v_req."requested_by"),
      'subject_type', v_req."subject_type",
      'subject_id', v_req."subject_id",
      'summary', left(v_req."action" || coalesce(': ' || v_req."reason", ''), 140),
      'recipients', to_jsonb(v_recipients),
      'permission', v_permission,
      'exclude', case when approval_notify.kind in ('approved', 'rejected', 'expired') then '[]'::jsonb when coalesce((v_req."policy" ->> 'selfApproval')::boolean, false) then coalesce(v_req."policy" -> 'excludedUserIds', '[]'::jsonb) else to_jsonb(array_remove(array[v_req."requested_by"], null)) || coalesce(v_req."policy" -> 'excludedUserIds', '[]'::jsonb) end,
      'include_actor', approval_notify.kind in ('approved', 'rejected', 'expired'),
      'key', 'approval.' || approval_notify.kind || ':' || v_req."id"::text || ':' || v_req."step"::text || ':' || extract(epoch from now())::bigint::text,
      'data', jsonb_build_object('requestId', v_req."id", 'action', v_req."action", 'step', v_req."step")
    );
  v_hook := to_regprocedure('"public"."approval_notification"(uuid, text, jsonb)');
  if v_hook is not null then
    execute format('select %s($1, $2, $3)', v_hook::oid::regproc) into v_extra
      using v_req."id", approval_notify.kind, v_note;
    if v_extra is null then
      return;
    end if;
    v_note := v_note || (v_extra - 'data') || jsonb_build_object('data', coalesce(v_note -> 'data', '{}'::jsonb) || coalesce(v_extra -> 'data', '{}'::jsonb));
  end if;
  if better_supabase.import_run() is null then
    v_claims := current_setting('request.jwt.claims', true);
    perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
    perform "better_supabase"."notify"(v_note);
    perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.approval_step_users (
  tenant     uuid,
  approvers  jsonb,
  requester  uuid  DEFAULT NULL::uuid,
  manager_of text  DEFAULT NULL::text
)
  RETURNS SETOF uuid
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  return query
  select distinct s.u from (
    select u::uuid from jsonb_array_elements_text(coalesce(approval_step_users.approvers -> 'users', '[]'::jsonb)) u
    union
    select m."user_id" from "public"."memberships" m
    where m."organization_id" = approval_step_users.tenant and approval_step_users.approvers ->> 'role' is not null
      and m."role" = (select r."id" from "better_supabase"."roles" r where (r."id"::text = (approval_step_users.approvers ->> 'role')::text or r."key" = (approval_step_users.approvers ->> 'role')::text) order by (r."id"::text = (approval_step_users.approvers ->> 'role')::text) desc limit 1)
    union
    select t.u from (select tm."user_id" from "better_supabase"."team_members" tm where tm."team_id"::text = approval_step_users.approvers ->> 'team') t(u)
    where approval_step_users.approvers ->> 'team' is not null
    union
    select h.u from (select m."user_id" from "public"."memberships" m
        where m."organization_id" = approval_step_users.tenant
          and coalesce(better_supabase.can_user(m."user_id", 'tenant', approval_step_users.tenant, (approval_step_users.approvers ->> 'permission')), false)) h(u) where approval_step_users.approvers ->> 'permission' is not null
    union
    select (select mgr."user_id" from "better_supabase"."employees" me
      join "better_supabase"."employees" mgr on mgr."id" = me."manager_id"
      where me."tenant_id" = approval_step_users.tenant and (case when approval_step_users.manager_of is not null then me."id" = better_supabase.try_column_type(approval_step_users.manager_of, (null::"better_supabase"."employees")."id") else me."user_id" = approval_step_users.requester end)
        and mgr."user_id" is not null and mgr."status" <> 'offboarded' and (mgr."end_date" is null or mgr."end_date" >= current_date)
      limit 1)
    where coalesce((approval_step_users.approvers ->> 'manager')::boolean, false)
  ) s(u)
  where s.u is not null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.entitlement_price (
  tenant       uuid,
  line         text,
  list_price   bigint,
  subject_type text                     DEFAULT NULL::text,
  subject_id   text                     DEFAULT NULL::text,
  asset_id     uuid                     DEFAULT NULL::uuid,
  at           timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  currency     text                     DEFAULT NULL::text,
  override     text                     DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_ent jsonb;
  v_cov "better_supabase"."contract_coverages"%rowtype;
  v_price bigint := entitlement_price.list_price;
  v_covered boolean;
  v_reason text;
  v_overridden boolean := false;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', entitlement_price.tenant, 'contracts.read'), false)) then
    raise exception 'not allowed to read coverage' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if entitlement_price.line is null or entitlement_price.line not in ('labour', 'parts', 'travel') then
    raise exception 'line is labour, parts or travel' using errcode = '22023', hint = 'COVERAGE_INVALID';
  end if;
  if entitlement_price.list_price is null or entitlement_price.list_price < 0 then
    raise exception 'list_price is 0 or more minor units' using errcode = '22023', hint = 'COVERAGE_INVALID';
  end if;
  if entitlement_price.override is not null and entitlement_price.override not in ('covered', 'billable') then
    raise exception 'override is covered or billable' using errcode = '22023', hint = 'COVERAGE_INVALID';
  end if;
  v_ent := "better_supabase"."entitlement_for"(entitlement_price.tenant, entitlement_price.subject_type, entitlement_price.subject_id, entitlement_price.asset_id, entitlement_price.at, entitlement_price.line);
  v_covered := (v_ent ->> 'covered')::boolean;
  v_reason := v_ent ->> 'reason';
  if v_covered then
    select * into v_cov from "better_supabase"."contract_coverages" x where x."id" = (v_ent ->> 'coverageId')::uuid;
    if v_cov."price_rule" = 'included' then
      v_price := 0;
    elsif v_cov."price_rule" = 'discount' then
      v_price := round(entitlement_price.list_price * (10000 - v_cov."discount_bps") / 10000.0)::bigint;
    elsif entitlement_price.currency is null or entitlement_price.currency = v_cov."rate_currency" then
      v_price := v_cov."rate_amount";
    else
      v_covered := false;
      v_reason := 'the coverage rate is in ' || v_cov."rate_currency" || ', not ' || entitlement_price.currency;
    end if;
  end if;
  if entitlement_price.override is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', entitlement_price.tenant, 'contracts.override'), false)) then
      raise exception 'not allowed to override coverage' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
    end if;
    v_overridden := true;
    v_covered := entitlement_price.override = 'covered';
    v_price := case when v_covered then 0 else entitlement_price.list_price end;
    v_reason := 'overridden to ' || entitlement_price.override || ' (' || coalesce(v_reason, 'no coverage') || ')';
    perform "better_supabase".emit_event('contract_coverage.override_applied', jsonb_build_object('organizationId', entitlement_price.tenant, 'coverageId', v_ent -> 'coverageId', 'line', entitlement_price.line, 'override', entitlement_price.override), 'coverages/' || coalesce(v_ent ->> 'coverageId', 'none'), (entitlement_price.tenant::text)::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract_coverage.override_applied',
    category => 'billing',
    target_type => 'contract_coverage',
    record_id => coalesce(v_ent ->> 'coverageId', 'none'),
    summary => 'overrode a coverage price',
    tenant => (entitlement_price.tenant::text)::uuid,
    metadata => jsonb_build_object('organizationId', entitlement_price.tenant, 'coverageId', v_ent -> 'coverageId', 'line', entitlement_price.line, 'override', entitlement_price.override)
  );
  end if;
  return jsonb_build_object('price', v_price::text, 'listPrice', entitlement_price.list_price::text, 'covered', v_covered,
    'source', v_ent -> 'source', 'coverageId', v_ent -> 'coverageId', 'contractId', v_ent -> 'contractId',
    'warning', v_ent -> 'warning', 'reason', v_reason, 'overridden', v_overridden);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.log_view_run (
  view_id uuid,
  rows    integer,
  channel text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."shared_views";
begin
  if log_view_run.channel is null or log_view_run.channel not in ('api', 'csv', 'odata', 'mcp') then
    raise exception 'channel must be one of api, csv, odata, mcp' using errcode = '22023', hint = 'SAVED_VIEW_PUBLISH_INVALID';
  end if;
  if log_view_run.rows is null or log_view_run.rows < 0 then
    raise exception 'rows must be zero or more' using errcode = '22023', hint = 'SAVED_VIEW_PUBLISH_INVALID';
  end if;
  select * into v_row from "better_supabase"."shared_views" where "id" = log_view_run.view_id;
  if not found or not (auth.role() = 'service_role'
    or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'saved_views.read'), false) and (
      (v_row."scope" = 'user' and coalesce(v_row."owner_id" = auth.uid(), false))
      or (v_row."scope" = 'team' and v_row."team_id" in (select t::text from "better_supabase"."team_ids_of"((select auth.uid())) t))
      or v_row."scope" = 'tenant'))) or not v_row."published" then
    raise exception 'saved view not found' using errcode = 'P0002', hint = 'SAVED_VIEW_NOT_FOUND';
  end if;
  perform better_supabase.audit_event(
    event_type => 'saved_view.queried',
    category => 'read',
    target_type => 'saved_view',
    record_id => log_view_run.view_id::text,
    target_label => v_row."tool_name",
    summary => 'Read ' || log_view_run.rows::text || ' row(s) of ' || v_row."tool_name" || ' through ' || log_view_run.channel,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', log_view_run.view_id, 'toolName', v_row."tool_name", 'version', v_row."published_version", 'rows', log_view_run.rows, 'channel', log_view_run.channel)
  );
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.save_charge_rule (
  tenant  uuid,
  attrs   jsonb,
  rule_id uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_old "better_supabase"."billing_charge_rules"%rowtype;
  v_row "better_supabase"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "better_supabase"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."tenant_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce((case v_subject_type
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (v_subject_id)::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (v_subject_id)::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (v_subject_id)::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (v_subject_id)::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (v_subject_id)::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (v_subject_id)::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (v_subject_id)::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (v_subject_id)::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (v_subject_id)::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (v_subject_id)::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (v_subject_id)::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (v_subject_id)::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (v_subject_id)::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (v_subject_id)::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (v_subject_id)::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (v_subject_id)::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (v_subject_id)::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (v_subject_id)::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (v_subject_id)::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (v_subject_id)::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (v_subject_id)::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (v_subject_id)::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (v_subject_id)::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (v_subject_id)::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (v_subject_id)::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (v_subject_id)::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (v_subject_id)::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (v_subject_id)::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (v_subject_id)::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (v_subject_id)::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (v_subject_id)::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (v_subject_id)::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (v_subject_id)::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (v_subject_id)::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (v_subject_id)::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (v_subject_id)::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (v_subject_id)::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (v_subject_id)::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (v_subject_id)::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (v_subject_id)::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (v_subject_id)::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (v_subject_id)::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (v_subject_id)::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (v_subject_id)::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (v_subject_id)::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (v_subject_id)::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (v_subject_id)::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (v_subject_id)::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (v_subject_id)::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (v_subject_id)::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (v_subject_id)::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (v_subject_id)::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (v_subject_id)::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (v_subject_id)::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (v_subject_id)::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (v_subject_id)::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (v_subject_id)::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (v_subject_id)::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (v_subject_id)::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (v_subject_id)::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (v_subject_id)::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (v_subject_id)::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (v_subject_id)::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (v_subject_id)::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (v_subject_id)::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (v_subject_id)::uuid)
      else null::text
    end) = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce((case v_ref_type
      when 'message' then (select s."tenant_id"::text from "better_supabase"."messages" s where s."id" = (v_ref_id)::uuid)
      when 'conversation' then (select s."tenant_id"::text from "better_supabase"."conversations" s where s."id" = (v_ref_id)::uuid)
      when 'channel' then (select s."tenant_id"::text from "better_supabase"."channels" s where s."id" = (v_ref_id)::uuid)
      when 'company' then (select s."tenant_id"::text from "better_supabase"."companies" s where s."id" = (v_ref_id)::uuid)
      when 'person' then (select s."tenant_id"::text from "better_supabase"."people" s where s."id" = (v_ref_id)::uuid)
      when 'deal' then (select s."tenant_id"::text from "better_supabase"."deals" s where s."id" = (v_ref_id)::uuid)
      when 'course' then (select s."tenant_id"::text from "better_supabase"."courses" s where s."id" = (v_ref_id)::uuid)
      when 'post' then (select s."tenant_id"::text from "better_supabase"."posts" s where s."id" = (v_ref_id)::uuid)
      when 'activity' then (select s."tenant_id"::text from "better_supabase"."activities" s where s."id" = (v_ref_id)::uuid)
      when 'quote' then (select s."tenant_id"::text from "better_supabase"."quotes" s where s."id" = (v_ref_id)::uuid)
      when 'work_item' then (select s."tenant_id"::text from "better_supabase"."work_items" s where s."id" = (v_ref_id)::uuid)
      when 'work_project' then (select s."tenant_id"::text from "better_supabase"."work_projects" s where s."id" = (v_ref_id)::uuid)
      when 'employee' then (select s."tenant_id"::text from "better_supabase"."employees" s where s."id" = (v_ref_id)::uuid)
      when 'ledger_account' then (select s."tenant_id"::text from "better_supabase"."ledger_accounts" s where s."id" = (v_ref_id)::uuid)
      when 'invoice' then (select s."tenant_id"::text from "better_supabase"."invoices" s where s."id" = (v_ref_id)::uuid)
      when 'product' then (select s."tenant_id"::text from "better_supabase"."products" s where s."id" = (v_ref_id)::uuid)
      when 'product_variant' then (select s."tenant_id"::text from "better_supabase"."product_variants" s where s."id" = (v_ref_id)::uuid)
      when 'rfq' then (select s."tenant_id"::text from "better_supabase"."rfqs" s where s."id" = (v_ref_id)::uuid)
      when 'till' then (select s."tenant_id"::text from "better_supabase"."tills" s where s."id" = (v_ref_id)::uuid)
      when 'order' then (select s."tenant_id"::text from "better_supabase"."orders" s where s."id" = (v_ref_id)::uuid)
      when 'calendar_event' then (select s."tenant_id"::text from "better_supabase"."calendar_events" s where s."id" = (v_ref_id)::uuid)
      when 'booking' then (select s."tenant_id"::text from "better_supabase"."bookings" s where s."id" = (v_ref_id)::uuid)
      when 'asset' then (select s."tenant_id"::text from "better_supabase"."assets" s where s."id" = (v_ref_id)::uuid)
      when 'asset_location' then (select s."tenant_id"::text from "better_supabase"."asset_locations" s where s."id" = (v_ref_id)::uuid)
      when 'lease' then (select s."tenant_id"::text from "better_supabase"."leases" s where s."id" = (v_ref_id)::uuid)
      when 'rental' then (select s."tenant_id"::text from "better_supabase"."rentals" s where s."id" = (v_ref_id)::uuid)
      when 'financing_agreement' then (select s."tenant_id"::text from "better_supabase"."financing_agreements" s where s."id" = (v_ref_id)::uuid)
      when 'expense_report' then (select s."tenant_id"::text from "better_supabase"."expense_reports" s where s."id" = (v_ref_id)::uuid)
      when 'expense_line' then (select s."tenant_id"::text from "better_supabase"."expense_lines" s where s."id" = (v_ref_id)::uuid)
      when 'donation_fund' then (select s."tenant_id"::text from "better_supabase"."donation_funds" s where s."id" = (v_ref_id)::uuid)
      when 'warranty_claim' then (select s."tenant_id"::text from "better_supabase"."warranty_claims" s where s."id" = (v_ref_id)::uuid)
      when 'work_order' then (select s."tenant_id"::text from "better_supabase"."work_orders" s where s."id" = (v_ref_id)::uuid)
      when 'shipment' then (select s."tenant_id"::text from "better_supabase"."shipments" s where s."id" = (v_ref_id)::uuid)
      when 'contract' then (select s."tenant_id"::text from "better_supabase"."contracts" s where s."id" = (v_ref_id)::uuid)
      when 'control' then (select s."tenant_id"::text from "better_supabase"."controls" s where s."id" = (v_ref_id)::uuid)
      when 'compliance_policy' then (select s."tenant_id"::text from "better_supabase"."compliance_policies" s where s."id" = (v_ref_id)::uuid)
      when 'qualification_type' then (select s."tenant_id"::text from "better_supabase"."qualification_types" s where s."id" = (v_ref_id)::uuid)
      when 'risk' then (select s."tenant_id"::text from "better_supabase"."risks" s where s."id" = (v_ref_id)::uuid)
      when 'case' then (select s."tenant_id"::text from "better_supabase"."cases" s where s."id" = (v_ref_id)::uuid)
      when 'inspection' then (select s."tenant_id"::text from "better_supabase"."inspections" s where s."id" = (v_ref_id)::uuid)
      when 'inspection_program' then (select s."tenant_id"::text from "better_supabase"."inspection_programs" s where s."id" = (v_ref_id)::uuid)
      when 'inspection_finding' then (select s."tenant_id"::text from "better_supabase"."inspection_findings" s where s."id" = (v_ref_id)::uuid)
      when 'form' then (select s."tenant_id"::text from "better_supabase"."forms" s where s."id" = (v_ref_id)::uuid)
      when 'meeting' then (select s."tenant_id"::text from "better_supabase"."meetings" s where s."id" = (v_ref_id)::uuid)
      when 'meeting_decision' then (select s."tenant_id"::text from "better_supabase"."meeting_decisions" s where s."id" = (v_ref_id)::uuid)
      when 'maintenance_plan' then (select s."tenant_id"::text from "better_supabase"."maintenance_plans" s where s."id" = (v_ref_id)::uuid)
      when 'dam_usage_right' then (select s."tenant_id"::text from "better_supabase"."dam_usage_rights" s where s."id" = (v_ref_id)::uuid)
      when 'lims_sample' then (select s."tenant_id"::text from "better_supabase"."lims_samples" s where s."id" = (v_ref_id)::uuid)
      when 'tax_code' then (select s."tenant_id"::text from "better_supabase"."tax_codes" s where s."id" = (v_ref_id)::uuid)
      when 'production_order' then (select s."tenant_id"::text from "better_supabase"."production_orders" s where s."id" = (v_ref_id)::uuid)
      when 'work_center' then (select s."tenant_id"::text from "better_supabase"."work_centers" s where s."id" = (v_ref_id)::uuid)
      when 'bank_account' then (select s."tenant_id"::text from "better_supabase"."bank_accounts" s where s."id" = (v_ref_id)::uuid)
      when 'care_plan' then (select s."tenant_id"::text from "better_supabase"."care_plans" s where s."id" = (v_ref_id)::uuid)
      when 'incident' then (select s."tenant_id"::text from "better_supabase"."incidents" s where s."id" = (v_ref_id)::uuid)
      when 'advisory' then (select s."tenant_id"::text from "better_supabase"."advisories" s where s."id" = (v_ref_id)::uuid)
      when 'advisory_product' then (select s."tenant_id"::text from "better_supabase"."advisory_products" s where s."id" = (v_ref_id)::uuid)
      when 'vulnerability' then (select s."tenant_id"::text from "better_supabase"."vulnerabilities" s where s."id" = (v_ref_id)::uuid)
      when 'content_entry' then (select s."tenant_id"::text from "better_supabase"."content_entries" s where s."id" = (v_ref_id)::uuid)
      when 'document' then (select s."tenant_id"::text from "better_supabase"."documents" s where s."id" = (v_ref_id)::uuid)
      when 'customer' then (select s."organization_id"::text from "public"."customers" s where s."id" = (v_ref_id)::uuid)
      when 'drive_node' then (select s."tenant_id"::text from "better_supabase"."drive_nodes" s where s."id" = (v_ref_id)::uuid)
      when 'organization' then (select s."id"::text from "public"."organizations" s where s."id" = (v_ref_id)::uuid)
      when 'application' then (select s."tenant_id"::text from "better_supabase"."applications" s where s."id" = (v_ref_id)::uuid)
      when 'change_request' then (select s."organization_id"::text from "public"."change_requests" s where s."id" = (v_ref_id)::uuid)
      when 'project' then (select s."organization_id"::text from "public"."projects" s where s."id" = (v_ref_id)::uuid)
      when 'task' then (select s."organization_id"::text from "public"."tasks" s where s."id" = (v_ref_id)::uuid)
      else null::text
    end) = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "better_supabase"."billing_charge_rules" ("tenant_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "better_supabase"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.start_ended_periods_closing (
  tenant uuid,
  as_of  date DEFAULT NULL::date,
  kind   text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."periods";
  v_moved jsonb := '[]'::jsonb;
  v_as_of date := coalesce(start_ended_periods_closing.as_of, current_date);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (start_ended_periods_closing.tenant is not null and coalesce(better_supabase.can('tenant', start_ended_periods_closing.tenant, 'periods.manage'), false))) then
    raise exception 'not allowed to move periods to closing' using errcode = '42501', hint = 'PERIOD_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."periods" x
    where x."tenant_id" = start_ended_periods_closing.tenant
      and x."status" = 'open'
      and x."ends_on" < v_as_of
      and (start_ended_periods_closing.kind is null or x."kind" = start_ended_periods_closing.kind)
    order by x."starts_on", x."id"
    for update
  loop
    update "better_supabase"."periods" x set "status" = 'closing' where x."id" = v_row."id" returning * into v_row;
    perform "better_supabase".emit_event('period.close_started', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status"), 'periods/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/periods');
  perform better_supabase.audit_event(
    event_type => 'period.close_started',
    category => 'data',
    target_type => 'period',
    record_id => v_row."id"::text,
    target_label => v_row."kind" || ' ' || v_row."starts_on"::text,
    summary => 'period close started',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status")
  );
    v_moved := v_moved || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status", 'closedAt', v_row."closed_at", 'closedBy', v_row."closed_by", 'createdAt', v_row."created_at"));
  end loop;
  return v_moved;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.start_period_closing (
  period_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."periods";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."periods" x where x."id" = start_period_closing.period_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'periods.read'), false))) then
    raise exception 'no such period' using errcode = 'P0002', hint = 'PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'periods.manage'), false))) then
    raise exception 'not allowed to move periods to closing' using errcode = '42501', hint = 'PERIOD_FORBIDDEN';
  end if;
  if v_row."status" <> 'open' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status", 'closedAt', v_row."closed_at", 'closedBy', v_row."closed_by", 'createdAt', v_row."created_at");
  end if;
  update "better_supabase"."periods" x set "status" = 'closing' where x."id" = v_row."id" returning * into v_row;
  perform "better_supabase".emit_event('period.close_started', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status"), 'periods/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/periods');
  perform better_supabase.audit_event(
    event_type => 'period.close_started',
    category => 'data',
    target_type => 'period',
    record_id => v_row."id"::text,
    target_label => v_row."kind" || ' ' || v_row."starts_on"::text,
    summary => 'period close started',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'kind', v_row."kind", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'status', v_row."status", 'closedAt', v_row."closed_at", 'closedBy', v_row."closed_by", 'createdAt', v_row."created_at");
end;
$function$;

CREATE INDEX accounting_allocation_rules_dimension_idx ON better_supabase.accounting_allocation_rules USING btree (dimension_id);

CREATE INDEX accounting_allocation_rules_source_account_idx ON better_supabase.accounting_allocation_rules USING btree (source_account_id);

CREATE INDEX accounting_allocation_runs_period_idx ON better_supabase.accounting_allocation_runs USING btree (period_id);

CREATE INDEX accounting_dimension_blocks_value_a_idx ON better_supabase.accounting_dimension_blocks USING btree (value_a_id);

CREATE INDEX accounting_dimension_defaults_dimension_idx ON better_supabase.accounting_dimension_defaults USING btree (dimension_id);

CREATE INDEX accounting_dimension_rules_dimension_idx ON better_supabase.accounting_dimension_rules USING btree (dimension_id);

CREATE INDEX accounting_dimension_rules_value_idx ON better_supabase.accounting_dimension_rules USING btree (value_id)
  WHERE (value_id IS NOT NULL);

CREATE INDEX accounting_posting_setup_cogs_account_idx ON better_supabase.accounting_posting_setup USING btree (cogs_account_id)
  WHERE (cogs_account_id IS NOT NULL);

CREATE INDEX accounting_posting_setup_purchase_account_idx ON better_supabase.accounting_posting_setup USING btree (purchase_account_id)
  WHERE (purchase_account_id IS NOT NULL);

CREATE INDEX accounting_posting_setup_sales_account_idx ON better_supabase.accounting_posting_setup USING btree (sales_account_id)
  WHERE (sales_account_id IS NOT NULL);

CREATE INDEX accounting_posting_setup_sales_discount_account_idx ON better_supabase.accounting_posting_setup USING btree (sales_discount_account_id)
  WHERE (sales_discount_account_id IS NOT NULL);

CREATE INDEX dispatch_bookings_technician_idx ON better_supabase.dispatch_bookings USING btree (technician_id)
  WHERE (technician_id IS NOT NULL);
