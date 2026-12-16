SET local check_function_bodies = off;

REVOKE ALL ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

ALTER TABLE "better_supabase"."webhook_deliveries"
  ADD COLUMN "read_permission" text;

ALTER TABLE "better_supabase"."webhook_endpoints"
  ADD COLUMN "owner_changed_at" timestamp WITH time zone;

CREATE OR REPLACE FUNCTION better_supabase.get_webhook_delivery (
  delivery uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_endpoint uuid;
  v_tenant uuid;
  v_enabled boolean;
begin
  select v."endpoint_id" into v_endpoint
  from "better_supabase"."webhook_deliveries" v where v."id" = get_webhook_delivery.delivery;
  if not found then
    return null;
  end if;
  select d."tenant_id", d."enabled" into v_tenant, v_enabled
  from "better_supabase"."webhook_endpoints" d where d."id" = v_endpoint;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhooks.read'), false) then
    return null;
  end if;
  return (
    select jsonb_build_object('id', v."id", 'endpointId', v."endpoint_id", 'type', v."event_type", 'status', v."status", 'attempt', v."attempt", 'responseStatus', v."response_status", 'durationMs', v."duration_ms", 'lastError', v."last_error", 'processedAt', v."processed_at", 'createdAt', v."created_at")
      || case when (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) or coalesce(better_supabase.can('tenant', v_tenant, coalesce(v."read_permission", 'webhooks.read')), false) then jsonb_build_object('payload', v."payload") else '{}'::jsonb end
    from "better_supabase"."webhook_deliveries" v where v."id" = get_webhook_delivery.delivery
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.own_webhook_endpoint()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) or auth.uid() is null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new."created_by" := auth.uid();
    return new;
  end if;
  if new."url" is distinct from old."url"
    or new."event_types" is distinct from old."event_types"
    or new."record_tables" is distinct from old."record_tables"
    or new."created_by" is distinct from old."created_by"
    or (new."enabled" and not old."enabled") then
    new."created_by" := auth.uid();
    new."owner_changed_at" := clock_timestamp();
    update "better_supabase"."webhook_deliveries" v
    set "status" = 'dead', "lease_expires_at" = null, "last_error" = 'The endpoint changed owner', "processed_at" = now(), "updated_at" = now()
    where v."endpoint_id" = new."id"
      and v."status" in ('pending', 'retrying', 'delivering');
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.publish_webhook_event (
  event_type      text,
  payload         jsonb,
  tenant          uuid  DEFAULT NULL::uuid,
  event_id        text  DEFAULT NULL::text,
  subject         text  DEFAULT NULL::text,
  read_permission text  DEFAULT NULL::text
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  inserted integer;
  segments text[] := string_to_array(publish_webhook_event.event_type, '.');
  patterns text[];
  v_permission text := coalesce(nullif(publish_webhook_event.read_permission, ''), 'webhooks.read');
  v_held text[];
begin
  if coalesce(publish_webhook_event.event_type, '') = '' then
    raise exception 'An event type is required' using errcode = '22023', hint = 'WEBHOOK_TYPE_REQUIRED';
  end if;
  patterns := array[publish_webhook_event.event_type, '*'] || array(
    select array_to_string(segments[1:i], '.') || '.*'
    from generate_series(1, cardinality(segments) - 1) i
  );
  v_held := array[v_permission, '*'] || array(
    select array_to_string(p[1:i], '.') || '.*'
    from (select string_to_array(v_permission, '.') as p) parts,
      generate_series(1, cardinality(parts.p) - 1) i
  );
  insert into "better_supabase"."webhook_deliveries" ("endpoint_id", "event_type", "payload", "tenant_id", "event_id", "subject", "read_permission")
  select d."id", publish_webhook_event.event_type, coalesce(publish_webhook_event.payload, '{}'), d."tenant_id", publish_webhook_event.event_id::text, publish_webhook_event.subject, v_permission
  from "better_supabase"."webhook_endpoints" d
  where d."enabled"
    and (d."tenant_id" = publish_webhook_event.tenant or (d."tenant_id" is null and publish_webhook_event.tenant is null))
    and d."event_types" && patterns
    and (case when d."created_by" is not null then coalesce(better_supabase.can_user(d."created_by", 'tenant', d."tenant_id", v_permission), false) else (case when "better_supabase"."default_service_principal"(d."tenant_id") is not null then coalesce(better_supabase.can_user("better_supabase"."default_service_principal"(d."tenant_id"), 'tenant', d."tenant_id", v_permission), false) else (publish_webhook_event.read_permission is null or coalesce(d."permissions" && v_held, false)) end) end)
  on conflict ("endpoint_id", "event_id") where "event_id" is not null do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.redeliver_webhook (
  delivery uuid
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_endpoint uuid;
  v_status text;
  v_created timestamptz;
  v_tenant uuid;
  v_enabled boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select v."endpoint_id", v."status", v."created_at" into v_endpoint, v_status, v_created
  from "better_supabase"."webhook_deliveries" v where v."id" = redeliver_webhook.delivery;
  if not found then
    raise exception 'Webhook delivery not found' using errcode = 'P0002', hint = 'WEBHOOK_DELIVERY_NOT_FOUND';
  end if;
  select d."tenant_id", d."enabled" into v_tenant, v_enabled
  from "better_supabase"."webhook_endpoints" d where d."id" = v_endpoint;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhooks.read'), false) then
    raise exception 'Webhook delivery not found' using errcode = 'P0002', hint = 'WEBHOOK_DELIVERY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhooks.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  if v_status in ('pending', 'delivering') then
    raise exception 'The delivery is still in progress' using errcode = 'PT409', hint = 'WEBHOOK_DELIVERY_IN_PROGRESS';
  end if;
  if not v_enabled then
    raise exception 'Webhook endpoint is disabled' using errcode = '55000', hint = 'WEBHOOK_ENDPOINT_DISABLED';
  end if;
  if exists (
    select 1 from "better_supabase"."webhook_endpoints" d
    where d."id" = v_endpoint and d."owner_changed_at" > v_created
  ) then
    raise exception 'The endpoint changed owner after this delivery was queued' using errcode = 'PT409', hint = 'WEBHOOK_DELIVERY_OWNER_CHANGED';
  end if;
  update "better_supabase"."webhook_deliveries" v
  set "status" = 'pending', "attempt" = 0, "available_at" = now(), "lease_expires_at" = null, "processed_at" = null, "last_error" = null, "updated_at" = now()
  where v."id" = redeliver_webhook.delivery;
  return redeliver_webhook.delivery;
end;
$function$;

CREATE TRIGGER bsb_webhook_endpoint_owner
  BEFORE INSERT OR UPDATE ON better_supabase.webhook_endpoints
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.own_webhook_endpoint();

REVOKE ALL ON FUNCTION "better_supabase"."own_webhook_endpoint"() FROM PUBLIC;

REVOKE ALL ("attempt") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("attempt") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("available_at") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("available_at") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("created_at") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("created_at") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("duration_ms") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("duration_ms") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("endpoint_id") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("endpoint_id") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("event_id") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("event_id") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("event_type") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("event_type") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("id") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("id") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("last_error") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("last_error") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("lease_expires_at") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("lease_expires_at") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("processed_at") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("processed_at") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("read_permission") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("read_permission") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("response_body") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("response_body") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("response_status") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("response_status") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("run_id") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("run_id") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("status") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("status") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("subject") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("subject") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("tenant_id") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("tenant_id") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";

REVOKE ALL ("updated_at") ON TABLE "better_supabase"."webhook_deliveries" FROM "authenticated";

GRANT SELECT ("updated_at") ON TABLE "better_supabase"."webhook_deliveries" TO "authenticated";
