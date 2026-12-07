SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.end_support_session_internal (
  session_id uuid,
  ended_by   text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  ended jsonb;
begin
  update "better_supabase"."support_sessions" s set "ended_at" = now(), "ended_by" = end_support_session_internal.ended_by
  where s."id" = session_id and s."ended_at" is null
  returning jsonb_build_object(
    'id', s."id",
    'admin_id', s."admin_id",
    'target_user_id', s."target_id",
    'reason', s."reason",
    'tenant', s."tenant_id",
    'read_only', s."read_only",
    'started_at', s."started_at",
    'expires_at', s."expires_at",
    'ended_at', s."ended_at",
    'ended_by', s."ended_by",
    'metadata', s."metadata",
    'kind', s."kind",
    'tenant_scoped', s."tenant_scoped",
    'grant_ref', s."grant_ref"
  ) into ended;
  if ended is null then
    return null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_support_end"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using session_id;
    end if;
  end;
  perform "better_supabase".emit_event('support_session.ended', jsonb_build_object('sessionId', ended ->> 'id', 'adminId', ended ->> 'admin_id', 'targetUserId', ended ->> 'target_user_id', 'reason', ended ->> 'reason', 'readOnly', (ended ->> 'read_only')::boolean, 'expiresAt', ended ->> 'expires_at', 'organizationId', ended ->> 'tenant', 'kind', coalesce(ended ->> 'kind', 'support'), 'tenantScoped', coalesce((ended ->> 'tenant_scoped')::boolean, false), 'endedBy', ended_by), 'support-sessions/' || session_id, ((ended ->> 'tenant')::uuid)::text, 'support_session.ended:' || session_id, 'better-supabase/impersonation');
  perform better_supabase.audit_event(
    event_type => 'support_session.ended',
    category => 'security',
    target_type => 'user',
    record_id => ended ->> 'target_user_id',
    tenant => ((ended ->> 'tenant')::uuid)::uuid,
    metadata => jsonb_build_object('session_id', session_id, 'ended_by', ended_by, 'kind', ended ->> 'kind'),
    idempotency_key => 'support_session.ended:' || session_id,
    actor_id => (ended ->> 'admin_id')::uuid,
    support_session => session_id,
    impersonated_by => (ended ->> 'admin_id')::uuid,
    impersonation_reason => ended ->> 'reason'
  );
  return ended;
end;
$function$;
