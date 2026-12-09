SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.transfer_ownership_for (
  organization uuid,
  new_owner    uuid,
  reason       text,
  former_role  text DEFAULT 'admin'::text
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."transfer_ownership_for"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION better_supabase.transfer_ownership_for (
  organization uuid,
  new_owner    uuid,
  reason       text,
  former_role  text DEFAULT 'admin'::text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_previous uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role or platform staff transfer ownership for an owner' using errcode = '42501', hint = 'ORGANIZATION_FORBIDDEN';
  end if;
  if nullif(btrim(reason), '') is null then
    raise exception 'A reason is required' using errcode = '22023', hint = 'ORGANIZATION_REASON_REQUIRED';
  end if;
  if not (exists (select 1 from "public"."organizations" o where o."id" = organization) and not better_supabase.tenant_disabled(organization)) then
    raise exception 'The organization is unavailable' using errcode = '42501', hint = 'ORGANIZATION_DISABLED';
  end if;
  if not ((select r."id" from "better_supabase"."roles" r where (r."id"::text = (former_role)::text or r."key" = (former_role)::text) order by (r."id"::text = (former_role)::text) desc limit 1) is not null) then
    raise exception 'Unknown role %', former_role using errcode = '22023', hint = 'ORGANIZATION_ROLE_UNKNOWN';
  end if;
  if not exists (select 1 from "public"."memberships" m where m."organization_id" = organization and m."user_id" = new_owner) then
    raise exception 'The new owner must be a member' using errcode = 'P0002', hint = 'ORGANIZATION_NOT_MEMBER';
  end if;
  if better_supabase.user_disabled(new_owner) then
    raise exception 'The new owner is disabled' using errcode = '42501', hint = 'ORGANIZATION_FORBIDDEN';
  end if;
  select coalesce(array_agg(m."user_id"), '{}') into v_previous from "public"."memberships" m
  where m."organization_id" = organization and m."user_id" <> new_owner and (select r."key" from "better_supabase"."roles" r where r."id" = m."role") = 'owner';
  update "public"."memberships" m set "role" = case
      when m."user_id" = new_owner then (select r."id" from "better_supabase"."roles" r where (r."id"::text = ('owner')::text or r."key" = ('owner')::text) order by (r."id"::text = ('owner')::text) desc limit 1)
      else (select r."id" from "better_supabase"."roles" r where (r."id"::text = (former_role)::text or r."key" = (former_role)::text) order by (r."id"::text = (former_role)::text) desc limit 1)
    end
  where m."organization_id" = organization
    and (m."user_id" = new_owner or m."user_id" = any (v_previous));
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_member_change"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using organization, new_owner, 'owner';
    end if;
  end;
  perform "better_supabase".emit_event('organization.ownership_transferred', jsonb_build_object('organizationId', organization::text, 'userId', new_owner, 'role', 'owner', 'previousOwnerIds', to_jsonb(v_previous), 'reason', reason), 'organizations/' || organization::text, (organization)::text, null, 'better-supabase/organizations');
  perform better_supabase.audit_event(
    event_type => 'organization.ownership_transferred',
    category => 'membership',
    target_type => 'user',
    record_id => new_owner::text,
    tenant => (organization)::uuid,
    metadata => jsonb_build_object('organizationId', organization::text, 'userId', new_owner, 'role', 'owner', 'previousOwnerIds', to_jsonb(v_previous), 'reason', reason)
  );
  return true;
end;
$function$;

REVOKE ALL ON FUNCTION "api"."transfer_ownership_for"(uuid, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."transfer_ownership_for"(uuid, uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."transfer_ownership_for"(uuid, uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."transfer_ownership_for"(uuid, uuid, text, text) TO "authenticated", "service_role";
