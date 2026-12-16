SET local check_function_bodies = off;

DROP POLICY "bsb_status_history_read" ON "better_supabase"."status_history";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."status_history";

CREATE OR REPLACE FUNCTION better_supabase.bsb_record_visible (
  p_table  text,
  p_column text,
  p_id     text
)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_found boolean;
begin
  execute format('select exists (select 1 from %1$s s where s.%2$I = better_supabase.try_column_type($1, (null::%1$s).%2$I))', p_table::regclass, p_column)
    into v_found using p_id;
  return coalesce(v_found, false);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.bsb_transition_change_request()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_op jsonb;
  v_flag text;
  v_flags text[];
  v_until timestamptz;
  v_paused boolean;
  v_version uuid;
  v_number integer;
  v_graph jsonb;
begin
  if tg_op = 'INSERT' then
    select v."id", v."version" into v_version, v_number
    from "better_supabase"."workflow_versions" v
    join "better_supabase"."workflow_definitions" d on d."id" = v."definition_id"
    where d."slug" = 'change-requests'
      and v."status"::text = 'published'
      and (d."tenant_id"::text = new."organization_id"::text or d."scope"::text = 'system')
    order by d."tenant_id" is null, v."version" desc
    limit 1;
    if v_version is null then
      raise exception 'the machine''s workflow has no published version' using errcode = '55000', hint = 'STATE_LIFECYCLE_UNPUBLISHED';
    end if;
    v_graph := "better_supabase"."lifecycle_graph"(v_version);
    if new."status" is null then
      new."status" := v_graph ->> 'initial';
    end if;
    if new."status" is null or not ((v_graph -> 'order') ? new."status"::text) then
      raise exception 'that status is not a stage of the machine''s workflow' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
    end if;
    
    insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "workflow_version_id")
    values (new."organization_id", 'change_request', new."id"::text, v_number, v_version)
    on conflict ("subject_type", "subject_id") do update set
      "version" = excluded."version",
      "workflow_version_id" = excluded."workflow_version_id",
      "updated_at" = now();
    return new;
  end if;
  if new."status" is not distinct from old."status" then
    v_op := nullif(current_setting('better_supabase.lifecycle_op', true), '')::jsonb;
    if v_op is not null and v_op ->> 'machine' = 'change_request' and v_op ->> 'id' = new."id"::text then
      case v_op ->> 'op'
        when 'pause' then
          if (v_op ->> 'until') is not null and (v_op ->> 'until')::timestamptz <= now() then
            raise exception 'a pause must end in the future' using errcode = '22023', hint = 'STATE_PAUSE_INVALID';
          end if;
          insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "paused_at", "pause_expires_at", "pause_reason", "paused_by")
          values (new."organization_id", 'change_request', new."id"::text, 1, now(), (v_op ->> 'until')::timestamptz, nullif(v_op ->> 'reason', ''), auth.uid())
          on conflict ("subject_type", "subject_id") do update set
            "paused_at" = excluded."paused_at",
            "pause_expires_at" = excluded."pause_expires_at",
            "pause_reason" = excluded."pause_reason",
            "paused_by" = excluded."paused_by",
            "updated_at" = now();
          perform set_config('better_supabase.lifecycle_changed', '1', true);
          perform "better_supabase".emit_event('change_request.status_paused', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text, 'until', v_op ->> 'until', 'reason', nullif(v_op ->> 'reason', '')), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
        when 'resume' then
          update "better_supabase"."subject_lifecycles" set "paused_at" = null, "pause_expires_at" = null, "pause_reason" = null, "paused_by" = null, "updated_at" = now()
          where "subject_type" = 'change_request' and "subject_id" = new."id"::text and "paused_at" is not null;
          if found then
            perform set_config('better_supabase.lifecycle_changed', '1', true);
            perform "better_supabase".emit_event('change_request.status_resumed', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
          end if;
        when 'flag' then
          v_flag := v_op ->> 'flag';
          if v_flag is null or not (v_flag = any ('{}'::text[])) then
            raise exception 'the machine has no such flag' using errcode = '22023', hint = 'STATE_FLAG_UNKNOWN';
          end if;
          select coalesce("flags", '{}') into v_flags from "better_supabase"."subject_lifecycles" where "subject_type" = 'change_request' and "subject_id" = new."id"::text for update;
          v_flags := coalesce(v_flags, '{}');
          if coalesce((v_op ->> 'enabled')::boolean, false) is distinct from (v_flag = any (v_flags)) then
            v_flags := case when coalesce((v_op ->> 'enabled')::boolean, false)
              then v_flags || v_flag else array_remove(v_flags, v_flag) end;
            insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "flags")
            values (new."organization_id", 'change_request', new."id"::text, 1, v_flags)
            on conflict ("subject_type", "subject_id") do update set
              "flags" = excluded."flags",
              "updated_at" = now();
            perform set_config('better_supabase.lifecycle_changed', '1', true);
            perform "better_supabase".emit_event('change_request.status_flagged', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text, 'flag', v_flag, 'enabled', coalesce((v_op ->> 'enabled')::boolean, false)), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
          end if;
        else
          raise exception 'unknown lifecycle change' using errcode = '22023', hint = 'STATE_LIFECYCLE_INVALID';
      end case;
    end if;
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  select "workflow_version_id" into v_version from "better_supabase"."subject_lifecycles"
  where "subject_type" = 'change_request' and "subject_id" = new."id"::text;
  if v_version is null then
    select v."id", v."version" into v_version, v_number
    from "better_supabase"."workflow_versions" v
    join "better_supabase"."workflow_definitions" d on d."id" = v."definition_id"
    where d."slug" = 'change-requests'
      and v."status"::text = 'published'
      and (d."tenant_id"::text = new."organization_id"::text or d."scope"::text = 'system')
    order by d."tenant_id" is null, v."version" desc
    limit 1;
    if v_version is null then
      raise exception 'the machine''s workflow has no published version' using errcode = '55000', hint = 'STATE_LIFECYCLE_UNPUBLISHED';
    end if;
    insert into "better_supabase"."subject_lifecycles" ("tenant_id", "subject_type", "subject_id", "version", "workflow_version_id")
    values (new."organization_id", 'change_request', new."id"::text, v_number, v_version)
    on conflict ("subject_type", "subject_id") do update set
      "version" = excluded."version",
      "workflow_version_id" = excluded."workflow_version_id",
      "updated_at" = now();
  end if;
  v_graph := "better_supabase"."lifecycle_graph"(v_version);
  if not coalesce((v_graph -> 'transitions' -> old."status"::text) ? new."status"::text, false) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  select "pause_expires_at", "paused_at" is not null into v_until, v_paused from "better_supabase"."subject_lifecycles" where "subject_type" = 'change_request' and "subject_id" = new."id"::text;
  if coalesce(v_paused, false) then
    if v_until is null or v_until > now() then
      raise exception 'the record is paused; resume it first' using errcode = '55000', hint = 'STATE_PAUSED';
    end if;
    update "better_supabase"."subject_lifecycles" set "paused_at" = null, "pause_expires_at" = null, "pause_reason" = null, "paused_by" = null, "updated_at" = now()
    where "subject_type" = 'change_request' and "subject_id" = new."id"::text;
    perform "better_supabase".emit_event('change_request.status_resumed', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."organization_id", 'change_request', new."id"::text, old."status"::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('change_request.status_changed', jsonb_build_object('organizationId', new."organization_id"::text, 'subjectType', 'change_request', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."status"::text, 'to', new."status"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/change_request/' || new."id"::text, (new."organization_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.bsb_transition_drive_node()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'INSERT' then
    
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."document_status" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'drive_node', new."id"::text, null::text, new."document_status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."document_status" is not distinct from old."document_status" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if new."document_status" is null or not (old."document_status" is null and new."document_status"::text = 'draft') and not (case old."document_status"::text when 'draft' then new."document_status"::text = any ('{in_review}'::text[]) when 'in_review' then new."document_status"::text = any ('{draft,effective}'::text[]) when 'effective' then new."document_status"::text = any ('{obsolete}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  -- The approvals module sets better_supabase.approval to the request it
  -- just approved before it makes the transition.
  if (case old."document_status"::text when 'in_review' then new."document_status"::text = any ('{effective}'::text[]) else false end)
    and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    and not exists (
      select 1 from "better_supabase"."approval_requests" a
      where a."id"::text = nullif(current_setting('better_supabase.approval', true), '')
        and a."status" = 'approved'
        and a."subject_type" = 'drive_node'
        and a."subject_id" = new."id"::text
    ) then
    raise exception 'that status change needs an approved request' using errcode = '42501', hint = 'STATE_APPROVAL_REQUIRED';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'drive_node', new."id"::text, old."document_status"::text, new."document_status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('drive_node.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'drive_node', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."document_status"::text, 'to', new."document_status"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/drive_node/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.bsb_transition_subscription()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'INSERT' then
    if new."status" is null then
      new."status" := 'draft';
    end if;
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."status" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'subscription', new."id"::text, null::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."status" is not distinct from old."status" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if not (case old."status"::text when 'draft' then new."status"::text = any ('{active,closed}'::text[]) when 'active' then new."status"::text = any ('{paused,closed}'::text[]) when 'paused' then new."status"::text = any ('{active,closed}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'subscription', new."id"::text, old."status"::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('subscription.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'subscription', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."status"::text, 'to', new."status"::text, 'transition', case old."status"::text || '>' || new."status"::text when 'draft>active' then 'activate' when 'active>paused' then 'pause' when 'paused>active' then 'resume' when 'draft>closed' then 'close' when 'active>closed' then 'close' when 'paused>closed' then 'close' end, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/subscription/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.bsb_transition_warranty_claim()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'INSERT' then
    if new."status" is null then
      new."status" := 'draft';
    end if;
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."status" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'warranty_claim', new."id"::text, null::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."status" is not distinct from old."status" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if not (case old."status"::text when 'draft' then new."status"::text = any ('{submitted}'::text[]) when 'submitted' then new."status"::text = any ('{approved,denied}'::text[]) when 'approved' then new."status"::text = any ('{closed}'::text[]) when 'denied' then new."status"::text = any ('{closed}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'warranty_claim', new."id"::text, old."status"::text, new."status"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('warranty_claim.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'warranty_claim', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."status"::text, 'to', new."status"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/warranty_claim/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.bsb_transition_work_item()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'INSERT' then
    if new."state" is null then
      new."state" := 'backlog';
    end if;
    -- An import run (ADR 0141) may insert a row in any status: one synthetic
    -- imported history row stands for how it got there, and no event fires.
    if better_supabase.import_run() is not null and new."state" is not null then
      insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'work_item', new."id"::text, null::text, new."state"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), 'imported', nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
    end if;
    
    
    return new;
  end if;
  if new."state" is not distinct from old."state" then
    return new;
  end if;
  -- An import may set a status the state machine would refuse. The import
  -- already checked the row.
  if better_supabase.import_run() is not null then
    return new;
  end if;
  if not (case old."state"::text when 'triage' then new."state"::text = any ('{backlog,unstarted,started,completed,canceled}'::text[]) when 'backlog' then new."state"::text = any ('{triage,unstarted,started,completed,canceled}'::text[]) when 'unstarted' then new."state"::text = any ('{triage,backlog,started,completed,canceled}'::text[]) when 'started' then new."state"::text = any ('{triage,backlog,unstarted,completed,canceled}'::text[]) when 'completed' then new."state"::text = any ('{triage,backlog,unstarted,started,canceled}'::text[]) when 'canceled' then new."state"::text = any ('{triage,backlog,unstarted,started,completed}'::text[]) else false end) then
    raise exception 'that status change is not allowed' using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'work_item', new."id"::text, old."state"::text, new."state"::text, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  
  perform "better_supabase".emit_event('work_item.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'work_item', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', old."state"::text, 'to', new."state"::text, 'transition', null, 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'statuses/work_item/' || new."id"::text, (new."tenant_id"::text)::text, null, 'better-supabase/state-machine');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.contract_apply_status (
  contract_id uuid,
  status      text,
  reason      text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."contracts"%rowtype;
  v_from text;
begin
  select * into v_row from "better_supabase"."contracts" x where x."id" = contract_apply_status.contract_id for update;
  if not found then
    raise exception 'contract not found' using errcode = 'P0002', hint = 'CONTRACT_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if v_from = contract_apply_status.status then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  update "better_supabase"."contracts" x set
    "status" = contract_apply_status.status,
    "starts_on" = case when contract_apply_status.status = 'active' then coalesce(x."starts_on", current_date) else x."starts_on" end,
    "signed_at" = case when contract_apply_status.status = 'active' and x."signature_request_id" is not null then now() else x."signed_at" end,
    "signature_request_id" = case when contract_apply_status.status in ('draft', 'in_review') then null else x."signature_request_id" end,
    "terminated_at" = case when contract_apply_status.status = 'terminated' then now() else x."terminated_at" end,
    "termination_reason" = case when contract_apply_status.status = 'terminated' then nullif(trim(contract_apply_status.reason), '') else x."termination_reason" end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase"."contract_schedule_renewal"(v_row."id");
  perform "better_supabase".emit_event('contract.status_changed', jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'status', v_row."status", 'previousStatus', v_from, 'from', v_from, 'to', contract_apply_status.status, 'transition', (case v_from || '>' || contract_apply_status.status when 'draft>in_review' then 'submit' when 'in_review>draft' then 'return' when 'in_review>out_for_signature' then 'send_for_signature' when 'out_for_signature>in_review' then 'recall' when 'in_review>active' then 'activate' when 'out_for_signature>active' then 'sign' when 'active>expired' then 'expire' when 'draft>terminated' then 'terminate' when 'in_review>terminated' then 'terminate' when 'out_for_signature>terminated' then 'terminate' when 'active>terminated' then 'terminate' end)), 'contracts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract.status_changed',
    category => 'data',
    target_type => 'contract',
    record_id => v_row."id"::text,
    summary => 'moved contract ' || v_row."title" || ' from ' || v_from || ' to ' || v_row."status",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'contractId', v_row."id", 'status', v_row."status", 'previousStatus', v_from, 'from', v_from, 'to', contract_apply_status.status, 'transition', (case v_from || '>' || contract_apply_status.status when 'draft>in_review' then 'submit' when 'in_review>draft' then 'return' when 'in_review>out_for_signature' then 'send_for_signature' when 'out_for_signature>in_review' then 'recall' when 'in_review>active' then 'activate' when 'out_for_signature>active' then 'sign' when 'active>expired' then 'expire' when 'draft>terminated' then 'terminate' when 'in_review>terminated' then 'terminate' when 'out_for_signature>terminated' then 'terminate' when 'active>terminated' then 'terminate' end))
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'title', v_row."title", 'description', v_row."description", 'counterpartyType', v_row."counterparty_type", 'counterpartyId', v_row."counterparty_id", 'ownerId', v_row."owner_id", 'status', v_row."status", 'value', v_row."value"::text, 'currency', v_row."currency", 'startsOn', v_row."starts_on", 'endsOn', v_row."ends_on", 'autoRenew', v_row."auto_renew", 'renewalMonths', v_row."renewal_months", 'noticeDays', v_row."notice_days", 'noticeDeadline', case when v_row."ends_on" is null then null else v_row."ends_on" - v_row."notice_days" end, 'renewedCount', v_row."renewed_count", 'signatureRequestId', v_row."signature_request_id", 'signedAt', v_row."signed_at", 'terminatedAt', v_row."terminated_at", 'terminationReason', v_row."termination_reason", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_dispatch_booking (
  work_order_id uuid,
  technician    uuid,
  starts_at     timestamp with time zone,
  ends_at       timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  substatus     text                     DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_order "better_supabase"."work_orders"%rowtype;
  v_focal "better_supabase"."dispatch_bookings"%rowtype;
  v_open bigint;
  v_completed bigint;
  v_on_site bigint;
  v_en_route bigint;
  v_flag boolean;
  v_status text;
  v_from text;
  v_row "better_supabase"."dispatch_bookings"%rowtype;
  v_starts timestamptz := create_dispatch_booking.starts_at;
  v_ends timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_order from "better_supabase"."work_orders" x where x."id" = create_dispatch_booking.work_order_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'dispatch.manage'), false)) then
    raise exception 'work order not found' using errcode = 'P0002', hint = 'DISPATCH_NOT_FOUND';
  end if;
  if v_order."status" in ('done', 'cancelled') then
    raise exception 'a done or cancelled work order takes no booking' using errcode = '55000', hint = 'DISPATCH_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."work_order_postings" po where po."work_order_id" = v_order."id") then
    raise exception 'the work order is posted and can''t change' using errcode = '55000', hint = 'DISPATCH_POSTED';
  end if;
  if v_starts is null then
    raise exception 'a booking needs a start' using errcode = '22023', hint = 'DISPATCH_SLOT_INVALID';
  end if;
  v_ends := coalesce(create_dispatch_booking.ends_at, v_starts + '1 hour'::interval);
  if not coalesce(better_supabase.can_user(create_dispatch_booking.technician, 'tenant', v_order."tenant_id", 'dispatch.work'), false) then
    raise exception 'the technician is not a member who can do field work here' using errcode = '22023', hint = 'DISPATCH_TECHNICIAN_INVALID';
  end if;
  if v_ends <= v_starts then
    raise exception 'a slot ends after it starts' using errcode = '22023', hint = 'DISPATCH_SLOT_INVALID';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('bsb:dispatch:' || create_dispatch_booking.technician::text, 0));
  if exists (
    select 1 from "better_supabase"."dispatch_bookings" o
    where o."tenant_id" = v_order."tenant_id" and o."technician_id" = create_dispatch_booking.technician
      and o."id" is distinct from null::uuid
      and o."status" in ('scheduled', 'en_route', 'on_site')
      and o."starts_at" < v_ends and o."ends_at" > v_starts
  ) then
    raise exception 'the technician already has a booking in that slot' using errcode = '23P01', hint = 'DISPATCH_SLOT_TAKEN';
  end if;
  begin
    insert into "better_supabase"."dispatch_bookings" ("tenant_id", "work_order_id", "technician_id", "starts_at", "ends_at", "substatus", "created_by")
    values (v_order."tenant_id", v_order."id", create_dispatch_booking.technician, v_starts, v_ends, nullif(btrim(create_dispatch_booking.substatus), ''), auth.uid())
    returning * into v_row;
  exception when check_violation then
    raise exception 'a substatus has 1 to 60 characters' using errcode = '22023', hint = 'DISPATCH_BOOKING_INVALID';
  end;
  perform "better_supabase".emit_event('dispatch_booking.created', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at"), 'work-orders/' || v_row."work_order_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/dispatch');
  perform better_supabase.audit_event(
    event_type => 'dispatch_booking.created',
    category => 'data',
    target_type => 'dispatch_booking',
    record_id => v_row."id"::text,
    summary => 'created booking',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at")
  );
  select
    count(*) filter (where y."status" in ('scheduled', 'en_route', 'on_site')),
    count(*) filter (where y."status" = 'completed'),
    count(*) filter (where y."status" = 'on_site'),
    count(*) filter (where y."status" = 'en_route'),
    coalesce(bool_or(y."completes_work_order"), false)
  into v_open, v_completed, v_on_site, v_en_route, v_flag
  from "better_supabase"."dispatch_bookings" y where y."work_order_id" = v_order."id";
  v_status := case
    when v_flag or (v_open = 0 and v_completed > 0) then 'done'
    when v_open = 0 then 'unscheduled'
    when v_on_site > 0 then 'on_site'
    when v_en_route > 0 then 'en_route'
    else 'scheduled'
  end;
  select * into v_focal from "better_supabase"."dispatch_bookings" y
  where y."work_order_id" = v_order."id" and y."status" <> 'cancelled'
  order by
    case y."status" when 'on_site' then 0 when 'en_route' then 1 when 'scheduled' then 2 else 3 end,
    case when y."status" = 'completed' then null else y."starts_at" end nulls last,
    y."ends_at" desc, y."id"
  limit 1;
  v_from := v_order."status";
  update "better_supabase"."work_orders" x set
    "status" = v_status,
    "technician_id" = v_focal."technician_id",
    "starts_at" = v_focal."starts_at",
    "ends_at" = v_focal."ends_at",
    "en_route_at" = case when v_status = 'en_route' and x."en_route_at" is null then now() else x."en_route_at" end,
    "arrived_at" = case when v_status = 'on_site' and x."arrived_at" is null then now() else x."arrived_at" end,
    "completed_at" = case when v_status = 'done' and x."completed_at" is null then now() else x."completed_at" end,
    "updated_at" = now()
  where x."id" = v_order."id"
  returning * into v_order;
  if v_from is distinct from v_status then
    perform "better_supabase".emit_event('work_order.status_changed', jsonb_build_object('organizationId', v_order."tenant_id"::text, 'id', v_order."id", 'from', v_from, 'to', v_status, 'transition', (case v_from || '>' || v_status when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'technicianId', v_order."technician_id", 'startsAt', v_order."starts_at"), 'work-orders/' || v_order."id"::text, (v_order."tenant_id")::text, null, 'better-supabase/dispatch');
  perform better_supabase.audit_event(
    event_type => 'work_order.status_changed',
    category => 'data',
    target_type => 'work_order',
    record_id => v_order."id"::text,
    target_label => v_order."title",
    summary => 'work order ' || replace(v_status, '_', ' '),
    tenant => (v_order."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_order."tenant_id"::text, 'id', v_order."id", 'from', v_from, 'to', v_status, 'transition', (case v_from || '>' || v_status when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'technicianId', v_order."technician_id", 'startsAt', v_order."starts_at")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'status', v_row."status", 'substatus', v_row."substatus", 'completesWorkOrder', v_row."completes_work_order", 'enRouteAt', v_row."en_route_at", 'arrivedAt', v_row."arrived_at", 'completedAt', v_row."completed_at", 'cancelledAt', v_row."cancelled_at", 'note', v_row."note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_accounting_entry_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>posted' then 'post' when 'posted>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the accounting entry can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_application_state()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."state"::text;
  v_to := new."state"::text;
  v_move := (case v_from || '>' || v_to when 'active>hired' then 'hire' when 'rejected>hired' then 'hire' when 'withdrawn>hired' then 'hire' when 'active>rejected' then 'reject' when 'hired>rejected' then 'reject' when 'withdrawn>rejected' then 'reject' when 'active>withdrawn' then 'withdraw' when 'hired>withdrawn' then 'withdraw' when 'rejected>withdrawn' then 'withdraw' when 'hired>active' then 'reopen' when 'rejected>active' then 'reopen' when 'withdrawn>active' then 'reopen' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('hire', 'reject', 'withdraw') or (v_move is null and v_to in ('hired', 'rejected', 'withdrawn')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the application can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('hire', 'reject', 'withdraw', 'reopen') then coalesce(better_supabase.can('tenant', new."tenant_id", 'hiring.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_bank_transaction_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'unmatched>matched' then 'match' when 'matched>unmatched' then 'unmatch' when 'unmatched>ignored' then 'ignore' when 'ignored>unmatched' then 'restore' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the bank transaction can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('match', 'unmatch', 'ignore', 'restore') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_billing_charge_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'approved>invoiced' then 'invoice' when 'invoiced>approved' then 'release' when 'pending>voided' then 'void' when 'approved>voided' then 'void' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('approve') then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the billing charge can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('approve') then coalesce(better_supabase.can('tenant', new."tenant_id", 'billable_time.approve'), false) when v_move in ('invoice') then coalesce(better_supabase.can('tenant', new."tenant_id", 'billable_time.invoice'), false) when v_move in ('void') then coalesce(better_supabase.can('tenant', new."tenant_id", 'billable_time.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_cart_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'open>converted' then 'convert' when 'open>abandoned' then 'abandon' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the cart can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_contract_obligation_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'open>done' then 'complete' when 'waived>done' then 'complete' when 'open>waived' then 'waive' when 'done>waived' then 'waive' when 'done>open' then 'reopen' when 'waived>open' then 'reopen' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the contract obligation can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('complete', 'waive', 'reopen') then coalesce(better_supabase.can('tenant', new."tenant_id", 'contracts.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_contract_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>in_review' then 'submit' when 'in_review>draft' then 'return' when 'in_review>out_for_signature' then 'send_for_signature' when 'out_for_signature>in_review' then 'recall' when 'in_review>active' then 'activate' when 'out_for_signature>active' then 'sign' when 'active>expired' then 'expire' when 'draft>terminated' then 'terminate' when 'in_review>terminated' then 'terminate' when 'out_for_signature>terminated' then 'terminate' when 'active>terminated' then 'terminate' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('activate', 'sign') or (v_move is null and v_to in ('active')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the contract can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('submit', 'return') then coalesce(better_supabase.can('tenant', new."tenant_id", 'contracts.write'), false) when v_move in ('send_for_signature', 'recall', 'activate', 'terminate') then coalesce(better_supabase.can('tenant', new."tenant_id", 'contracts.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_dispatch_booking_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'scheduled>en_route' then 'depart' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'on_site>completed' then 'complete' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the dispatch booking can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('depart', 'arrive', 'complete', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'dispatch.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_employee_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'preboarding>active' then 'activate' when 'on_leave>active' then 'activate' when 'offboarded>active' then 'activate' when 'preboarding>on_leave' then 'start_leave' when 'active>on_leave' then 'start_leave' when 'offboarded>on_leave' then 'start_leave' when 'active>preboarding' then 'preboard' when 'on_leave>preboarding' then 'preboard' when 'offboarded>preboarding' then 'preboard' when 'preboarding>offboarded' then 'offboard' when 'active>offboarded' then 'offboard' when 'on_leave>offboarded' then 'offboard' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the employee can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('activate', 'start_leave', 'preboard', 'offboard') then coalesce(better_supabase.can('tenant', new."tenant_id", 'employees.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_fulfillment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>shipped' then 'ship' when 'shipped>delivered' then 'deliver' when 'pending>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the fulfillment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('ship', 'deliver', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'orders.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_hours_approval_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'pending>rejected' then 'reject' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('approve', 'reject') or (v_move is null and v_to in ('approved', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the hours approval can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('approve', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'billable_time.approve'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_invoice_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>issued' then 'issue' when 'issued>partially_paid' then 'part_pay' when 'uncollectible>partially_paid' then 'part_pay' when 'issued>paid' then 'pay' when 'partially_paid>paid' then 'pay' when 'uncollectible>paid' then 'pay' when 'partially_paid>issued' then 'reopen' when 'paid>issued' then 'reopen' when 'paid>partially_paid' then 'part_reopen' when 'draft>void' then 'void' when 'issued>void' then 'void' when 'issued>uncollectible' then 'write_off' when 'partially_paid>uncollectible' then 'write_off' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('void', 'write_off') or (v_move is null and v_to in ('void', 'uncollectible')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the invoice can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('issue', 'void', 'write_off') then coalesce(better_supabase.can('tenant', new."tenant_id", 'invoices.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_job_opening_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>open' then 'open' when 'closed>open' then 'open' when 'draft>closed' then 'close' when 'open>closed' then 'close' when 'open>draft' then 'unpublish' when 'closed>draft' then 'unpublish' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the job opening can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'unpublish') then coalesce(better_supabase.can('tenant', new."tenant_id", 'hiring.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_order_payment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'processing>requires_action' then 'require_action' when 'authorized>requires_action' then 'require_action' when 'requires_action>processing' then 'process' when 'authorized>processing' then 'process' when 'requires_action>authorized' then 'authorize' when 'processing>authorized' then 'authorize' when 'requires_action>succeeded' then 'succeed' when 'processing>succeeded' then 'succeed' when 'authorized>succeeded' then 'succeed' when 'failed>succeeded' then 'succeed' when 'cancelled>succeeded' then 'succeed' when 'requires_action>failed' then 'fail' when 'processing>failed' then 'fail' when 'authorized>failed' then 'fail' when 'succeeded>failed' then 'fail' when 'cancelled>failed' then 'fail' when 'requires_action>cancelled' then 'cancel' when 'processing>cancelled' then 'cancel' when 'authorized>cancelled' then 'cancel' when 'succeeded>cancelled' then 'cancel' when 'failed>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the order payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_order_refund_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>succeeded' then 'succeed' when 'pending>failed' then 'fail' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the order refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_order_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>confirmed' then 'confirm' when 'pending_payment>on_hold' then 'hold' when 'confirmed>on_hold' then 'hold' when 'on_hold>pending_payment' then 'release' when 'on_hold>confirmed' then 'release_confirmed' when 'pending_payment>paid' then 'pay' when 'confirmed>paid' then 'pay' when 'confirmed>fulfilled' then 'fulfill' when 'paid>fulfilled' then 'fulfill' when 'fulfilled>paid' then 'unfulfill' when 'fulfilled>completed' then 'complete' when 'draft>cancelled' then 'cancel' when 'pending_payment>cancelled' then 'cancel' when 'confirmed>cancelled' then 'cancel' when 'on_hold>cancelled' then 'cancel' when 'paid>refunded' then 'refund' when 'fulfilled>refunded' then 'refund' when 'completed>refunded' then 'refund' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('confirm') then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the order can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('confirm', 'hold', 'release', 'release_confirmed', 'fulfill', 'unfulfill', 'complete', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'orders.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payment_batch_item_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'open>posted' then 'post' when 'posted>paid' then 'pay' when 'paid>posted' then 'unpay' when 'open>cancelled' then 'cancel' when 'posted>cancelled' then 'cancel' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('post') then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment batch item can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('post', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.manage'), false) when v_move in ('pay', 'unpay') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payment_batch_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>posted' then 'post' when 'posted>reconciled' then 'reconcile' when 'reconciled>posted' then 'unreconcile' when 'draft>cancelled' then 'cancel' when 'posted>cancelled' then 'cancel' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('post') then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment batch can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('post', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.manage'), false) when v_move in ('reconcile', 'unreconcile') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payment_dispute_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'needs_response>under_review' then 'review' when 'under_review>needs_response' then 'ask' when 'needs_response>won' then 'win' when 'under_review>won' then 'win' when 'needs_response>lost' then 'lose' when 'under_review>lost' then 'lose' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment dispute can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payment_mandate_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>active' then 'activate' when 'pending>revoked' then 'revoke' when 'active>revoked' then 'revoke' when 'active>completed' then 'complete' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment mandate can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('revoke') then coalesce(better_supabase.can('tenant', new."tenant_id", 'payments.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payment_refund_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>succeeded' then 'succeed' when 'pending>failed' then 'fail' when 'pending>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment refund can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'processing>requires_action' then 'require_action' when 'authorized>requires_action' then 'require_action' when 'failed>requires_action' then 'require_action' when 'requires_action>processing' then 'process' when 'authorized>processing' then 'process' when 'failed>processing' then 'process' when 'requires_action>authorized' then 'authorize' when 'processing>authorized' then 'authorize' when 'failed>authorized' then 'authorize' when 'requires_action>succeeded' then 'succeed' when 'processing>succeeded' then 'succeed' when 'authorized>succeeded' then 'succeed' when 'failed>succeeded' then 'succeed' when 'requires_action>failed' then 'fail' when 'processing>failed' then 'fail' when 'authorized>failed' then 'fail' when 'requires_action>cancelled' then 'cancel' when 'processing>cancelled' then 'cancel' when 'authorized>cancelled' then 'cancel' when 'failed>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_payroll_run_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>exported' then 'export' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payroll run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('export') then coalesce(better_supabase.can('tenant', new."tenant_id", 'payroll_export.export'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_purchase_order_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>ordered' then 'place' when 'ordered>partially_received' then 'part_receive' when 'ordered>received' then 'receive' when 'partially_received>received' then 'receive' when 'draft>cancelled' then 'cancel' when 'ordered>cancelled' then 'cancel' when 'partially_received>cancelled' then 'cancel' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('place') or (v_move is null and v_to in ('ordered')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the purchase order can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('place', 'close', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'inventory.purchase'), false) when v_move in ('part_receive', 'receive') then coalesce(better_supabase.can('tenant', new."tenant_id", 'inventory.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_purchase_requisition_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'pending>rejected' then 'reject' when 'approved>ordered' then 'order' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('approve', 'reject') or (v_move is null and v_to in ('approved', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the purchase requisition can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('order') then coalesce(better_supabase.can('tenant', new."tenant_id", 'inventory.purchase'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  if v_move = 'approve' and exists (
    select 1 from "better_supabase"."approval_requests" a
    where a."subject_type" = 'purchase_requisition'
      and a."subject_id" = new."id"::text
      and a."action" = 'approve'
      and a."status" = 'pending'
  ) then
    raise exception 'that status change waits for its approval request' using errcode = '42501', hint = 'STATE_APPROVAL_REQUIRED';
  end if;
  if v_move = 'reject' and exists (
    select 1 from "better_supabase"."approval_requests" a
    where a."subject_type" = 'purchase_requisition'
      and a."subject_id" = new."id"::text
      and a."action" = 'approve'
      and a."status" = 'pending'
  ) then
    raise exception 'that status change waits for its approval request' using errcode = '42501', hint = 'STATE_APPROVAL_REQUIRED';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_quote_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>sent' then 'send' when 'changes_requested>sent' then 'send' when 'rejected>sent' then 'send' when 'withdrawn>sent' then 'send' when 'expired>sent' then 'send' when 'sent>viewed' then 'view' when 'sent>accepted' then 'accept' when 'viewed>accepted' then 'accept' when 'sent>rejected' then 'reject' when 'viewed>rejected' then 'reject' when 'sent>changes_requested' then 'request_changes' when 'viewed>changes_requested' then 'request_changes' when 'sent>expired' then 'expire' when 'viewed>expired' then 'expire' when 'sent>draft' then 'revise' when 'viewed>draft' then 'revise' when 'rejected>draft' then 'revise' when 'changes_requested>draft' then 'revise' when 'expired>draft' then 'revise' when 'withdrawn>draft' then 'revise' when 'draft>withdrawn' then 'withdraw' when 'sent>withdrawn' then 'withdraw' when 'viewed>withdrawn' then 'withdraw' when 'changes_requested>withdrawn' then 'withdraw' when 'expired>withdrawn' then 'withdraw' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('accept', 'reject', 'request_changes') or (v_move is null and v_to in ('accepted', 'rejected', 'changes_requested')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('send', 'revise', 'withdraw') then coalesce(better_supabase.can('tenant', new."tenant_id", 'quotes.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_return_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'requested>received' then 'receive' when 'requested>rejected' then 'reject' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('reject') or (v_move is null and v_to in ('rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the return can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('receive', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'orders.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_rfq_quote_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'withdrawn>submitted' then 'resubmit' when 'submitted>withdrawn' then 'withdraw' when 'submitted>awarded' then 'award' when 'submitted>rejected' then 'reject' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award', 'reject') or (v_move is null and v_to in ('awarded', 'rejected')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq quote can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('award', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_rfq_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>open' then 'open' when 'open>closed' then 'close' when 'open>awarded' then 'award' when 'closed>awarded' then 'award' when 'draft>cancelled' then 'cancel' when 'open>cancelled' then 'cancel' when 'closed>cancelled' then 'cancel' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('award') or (v_move is null and v_to in ('awarded')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('open', 'close', 'award', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'rfqs.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_rfq_supplier_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'invited>quoted' then 'quote' when 'invited>declined' then 'decline' when 'quoted>invited' then 'withdraw' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the rfq supplier can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_shift_assignment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'requested>assigned' then 'assign' when 'released>assigned' then 'assign' when 'released>requested' then 'request' when 'assigned>released' then 'release' when 'requested>released' then 'release' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the shift assignment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('assign', 'release') then coalesce(better_supabase.can('tenant', new."tenant_id", 'shifts.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_shift_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>published' then 'publish' when 'draft>canceled' then 'cancel' when 'published>canceled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the shift can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('publish', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'shifts.write'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_shift_swap_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'pending>rejected' then 'reject' when 'pending>canceled' then 'cancel' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('approve', 'reject', 'cancel') or (v_move is null and v_to in ('approved', 'rejected', 'canceled')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the shift swap can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('approve', 'reject') then coalesce(better_supabase.can('tenant', new."tenant_id", 'shifts.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_shipment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>label_created' then 'label' when 'in_transit>label_created' then 'label' when 'out_for_delivery>label_created' then 'label' when 'delivered>label_created' then 'label' when 'exception>label_created' then 'label' when 'returned>label_created' then 'label' when 'draft>in_transit' then 'move' when 'label_created>in_transit' then 'move' when 'out_for_delivery>in_transit' then 'move' when 'delivered>in_transit' then 'move' when 'exception>in_transit' then 'move' when 'returned>in_transit' then 'move' when 'draft>out_for_delivery' then 'take_out' when 'label_created>out_for_delivery' then 'take_out' when 'in_transit>out_for_delivery' then 'take_out' when 'delivered>out_for_delivery' then 'take_out' when 'exception>out_for_delivery' then 'take_out' when 'returned>out_for_delivery' then 'take_out' when 'draft>delivered' then 'deliver' when 'label_created>delivered' then 'deliver' when 'in_transit>delivered' then 'deliver' when 'out_for_delivery>delivered' then 'deliver' when 'exception>delivered' then 'deliver' when 'returned>delivered' then 'deliver' when 'draft>exception' then 'hold_up' when 'label_created>exception' then 'hold_up' when 'in_transit>exception' then 'hold_up' when 'out_for_delivery>exception' then 'hold_up' when 'delivered>exception' then 'hold_up' when 'returned>exception' then 'hold_up' when 'draft>returned' then 'return' when 'label_created>returned' then 'return' when 'in_transit>returned' then 'return' when 'out_for_delivery>returned' then 'return' when 'delivered>returned' then 'return' when 'exception>returned' then 'return' when 'draft>cancelled' then 'cancel' when 'label_created>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the shipment can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('label', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'shipments.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_stock_count_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  if tg_op = 'INSERT' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
    return null;
  end if;
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'open>posted' then 'post' when 'open>cancelled' then 'cancel' end);
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('post') or (v_move is null and v_to in ('posted')) then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the stock count can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('post', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'inventory.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_time_rule_run_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the time rule run can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('reverse') then coalesce(better_supabase.can('tenant', new."tenant_id", 'time_rules.run'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_transfer_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'draft>in_transit' then 'ship' when 'in_transit>received' then 'receive' when 'draft>cancelled' then 'cancel' when 'in_transit>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the transfer can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('ship', 'receive', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'inventory.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.guard_work_order_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (case v_from || '>' || v_to when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the work order can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('unschedule', 'schedule', 'depart', 'arrive', 'complete', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'dispatch.manage'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.ingest_tracking_events (
  carrier         text,
  tracking_number text,
  events          jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_ship "better_supabase"."shipments"%rowtype;
  v_count integer;
  v_status text;
  v_at timestamptz;
  v_from text;
begin
  select * into v_ship from "better_supabase"."shipments" x
    where x."carrier" = ingest_tracking_events.carrier
      and x."tracking_number" = ingest_tracking_events.tracking_number
    for update;
  if not found then
    return null;
  end if;
  if jsonb_typeof(ingest_tracking_events.events) is distinct from 'array' or jsonb_array_length(ingest_tracking_events.events) > 500 then
    raise exception 'pass the tracking events as an array of at most 500' using errcode = '22023', hint = 'SHIPMENT_TRACKING_INVALID';
  end if;
  begin
    with inserted as (
      insert into "better_supabase"."shipment_tracking_events" ("tenant_id", "shipment_id", "external_id", "status", "occurred_at", "description", "location", "source")
      select v_ship."tenant_id", v_ship."id", i ->> 'id', i ->> 'status', (i ->> 'occurredAt')::timestamptz, nullif(i ->> 'description', ''), nullif(i ->> 'location', ''), 'webhook'
      from jsonb_array_elements(ingest_tracking_events.events) i
      on conflict ("shipment_id", "external_id") do nothing
      returning 1
    )
    select count(*)::integer into v_count from inserted;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'each tracking event needs an id, a known status and an ISO 8601 occurredAt' using errcode = '22023', hint = 'SHIPMENT_TRACKING_INVALID';
  end;
  select t."status", t."occurred_at" into v_status, v_at
    from "better_supabase"."shipment_tracking_events" t
    where t."shipment_id" = v_ship."id"
    order by t."occurred_at" desc, array_position(array['label_created', 'in_transit', 'out_for_delivery', 'delivered', 'exception', 'returned']::text[], t."status") desc
    limit 1;
  if v_status is not null and v_ship."status" <> 'cancelled' and v_status <> v_ship."status" then
    v_from := v_ship."status";
    update "better_supabase"."shipments" x set
      "status" = v_status,
      "delivered_at" = case when v_status = 'delivered' then v_at end,
      "updated_at" = now()
    where x."id" = v_ship."id"
    returning * into v_ship;
    perform "better_supabase".emit_event('shipment.status_changed', jsonb_build_object('organizationId', v_ship."tenant_id"::text, 'id', v_ship."id", 'from', v_from, 'to', v_ship."status", 'transition', (case v_from || '>' || v_ship."status"::text when 'draft>label_created' then 'label' when 'in_transit>label_created' then 'label' when 'out_for_delivery>label_created' then 'label' when 'delivered>label_created' then 'label' when 'exception>label_created' then 'label' when 'returned>label_created' then 'label' when 'draft>in_transit' then 'move' when 'label_created>in_transit' then 'move' when 'out_for_delivery>in_transit' then 'move' when 'delivered>in_transit' then 'move' when 'exception>in_transit' then 'move' when 'returned>in_transit' then 'move' when 'draft>out_for_delivery' then 'take_out' when 'label_created>out_for_delivery' then 'take_out' when 'in_transit>out_for_delivery' then 'take_out' when 'delivered>out_for_delivery' then 'take_out' when 'exception>out_for_delivery' then 'take_out' when 'returned>out_for_delivery' then 'take_out' when 'draft>delivered' then 'deliver' when 'label_created>delivered' then 'deliver' when 'in_transit>delivered' then 'deliver' when 'out_for_delivery>delivered' then 'deliver' when 'exception>delivered' then 'deliver' when 'returned>delivered' then 'deliver' when 'draft>exception' then 'hold_up' when 'label_created>exception' then 'hold_up' when 'in_transit>exception' then 'hold_up' when 'out_for_delivery>exception' then 'hold_up' when 'delivered>exception' then 'hold_up' when 'returned>exception' then 'hold_up' when 'draft>returned' then 'return' when 'label_created>returned' then 'return' when 'in_transit>returned' then 'return' when 'out_for_delivery>returned' then 'return' when 'delivered>returned' then 'return' when 'exception>returned' then 'return' when 'draft>cancelled' then 'cancel' when 'label_created>cancelled' then 'cancel' end), 'trackingNumber', v_ship."tracking_number"), 'shipments/' || v_ship."id"::text, (v_ship."tenant_id")::text, null, 'better-supabase/shipments');
  end if;
  return jsonb_build_object('id', v_ship."id", 'organizationId', v_ship."tenant_id"::text, 'status', v_ship."status", 'recorded', v_count);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_purchase_order (
  purchase_order uuid,
  attrs          jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_order record;
  v_attrs jsonb := coalesce(invoice_from_purchase_order.attrs, '{}'::jsonb);
  v_wanted jsonb := invoice_from_purchase_order.attrs -> 'lines';
  v_open jsonb;
  v_lines jsonb;
  v_taken jsonb;
  v_invoice jsonb;
begin
  select * into v_order from "better_supabase"."purchase_orders" x where x."id" = invoice_from_purchase_order.purchase_order for update;
  if not found or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'inventory.read'), false))
    or not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', v_order."tenant_id", 'invoices.purchase'), false)) then
    raise exception 'no such purchase order you can bill' using errcode = 'P0002', hint = 'INVOICE_PURCHASE_ORDER_NOT_FOUND';
  end if;
  if v_wanted is not null and (jsonb_typeof(v_wanted) <> 'array' or exists (
    select 1 from jsonb_array_elements(v_wanted) w where jsonb_typeof(w) is distinct from 'object' or (w ->> 'id') is null
      or coalesce(w ->> 'quantity', '') !~ '^[0-9]{1,12}([.][0-9]{1,6})?$' or (w ->> 'quantity')::numeric <= 0)) then
    raise exception 'lines is a list of { id, quantity } with a positive quantity' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  -- Per line: received less billed. A bill entered by hand has no link, so its
  -- quantity is spread over the product's lines in their order.
  with billed as (
    select z."product_id"::text as variant, sum(z."quantity") as quantity
    from "better_supabase"."invoice_lines" z join "better_supabase"."invoices" b on b."id" = z."parent_id"
    where b."purchase_order_id" = v_order."id" and b."kind" = 'invoice'
      and b."status" <> 'void'
    group by 1
  ), rows as (
    select y."id" as id, y."variant_id"::text as variant, least(y."quantity_received", y."quantity_ordered")::numeric as received,
      coalesce(sum(least(y."quantity_received", y."quantity_ordered")) over (partition by y."variant_id" order by y."id" rows between unbounded preceding and 1 preceding), 0)::numeric as earlier,
      coalesce((select sum(k."quantity") from "better_supabase"."document_links" k where k."source_type" = 'purchase_order' and k."source_line_id" = y."id"::text
        and k."target_type" = 'invoice' and k."released_at" is null), 0)::numeric as taken
    from "better_supabase"."purchase_order_lines" y where y."purchase_order_id" = v_order."id"
  )
  select coalesce(jsonb_object_agg(r.id, r.received - greatest(r.taken, least(r.received, greatest(coalesce(b.quantity, 0) - r.earlier, 0)))), '{}'::jsonb)
    into v_open
  from rows r left join billed b on b.variant = r.variant;
  -- A line can be listed more than once; what counts is its sum.
  if exists (select 1 from jsonb_array_elements(coalesce(v_wanted, '[]'::jsonb)) w
    group by w ->> 'id' having sum((w ->> 'quantity')::numeric) > coalesce((v_open ->> (w ->> 'id'))::numeric, 0)) then
    raise exception 'a line is billed for more than was received and not yet billed' using errcode = '22023', hint = 'INVOICE_SOURCE_QUANTITY';
  end if;
  select jsonb_agg(jsonb_build_object('description', coalesce((select v."sku" from "better_supabase"."product_variants" v where v."id" = y."variant_id"), y."variant_id"::text),
      'quantity', q.quantity, 'unitAmount', y."unit_cost"::text, 'product', jsonb_build_object('type', 'product_variant', 'id', y."variant_id"::text), 'taxRateBps', y."tax_rate_bps", 'taxCode', y."tax_code") order by y."id"),
    jsonb_agg(jsonb_build_object('sourceLineId', y."id", 'quantity', q.quantity) order by y."id")
    into v_lines, v_taken
  from "better_supabase"."purchase_order_lines" y
  cross join lateral (
    select case when v_wanted is null then (v_open ->> y."id"::text)::numeric
      else (select sum((w ->> 'quantity')::numeric) from jsonb_array_elements(v_wanted) w where w ->> 'id' = y."id"::text) end as quantity
  ) q
  where y."purchase_order_id" = v_order."id" and q.quantity > 0;
  if v_lines is null then
    raise exception 'nothing was received that is not billed yet' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(v_order."tenant_id",
    jsonb_build_object('title', 'Purchase order' || coalesce(' ' || v_order."number"::text, ''), 'company', jsonb_build_object('type', v_order."supplier_type", 'id', v_order."supplier_id"))
      || (v_attrs - 'lines' - 'origin')
      || jsonb_build_object('direction', 'purchase', 'purchaseOrderId', v_order."id", 'currency', v_order."currency"),
    v_lines);
  perform "better_supabase"."record_document_flow"(v_order."tenant_id", 'purchase_order', v_order."id"::text, 'invoice', v_invoice ->> 'id', v_taken, 'copy', null);
  return v_invoice;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.invoice_from_sources (
  tenant      uuid,
  party       jsonb,
  source_refs jsonb,
  options     jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_refs jsonb := invoice_from_sources.source_refs;
  v_options jsonb := coalesce(invoice_from_sources.options, '{}'::jsonb);
  v_cand jsonb := '[]'::jsonb;
  v_time jsonb;
  v_time_seen integer := 0;
  v_time_ids jsonb;
  v_claimed jsonb;
  v_ref jsonb;
  v_group record;
  v_group_rows jsonb;
  v_lines jsonb;
  v_attrs jsonb;
  v_company jsonb;
  v_invoice jsonb;
  v_invoices jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb;
  v_link record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if better_supabase.import_run() is not null then
    raise exception 'sources are not invoiced in import mode; import the invoices instead' using errcode = '55000', hint = 'INVOICE_SOURCES_IMPORTING';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', invoice_from_sources.tenant, 'invoices.write'), false)) then
    raise exception 'not allowed to change invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if jsonb_typeof(invoice_from_sources.party) is distinct from 'object' or nullif(trim(invoice_from_sources.party ->> 'type'), '') is null
    or nullif(trim(invoice_from_sources.party ->> 'id'), '') is null then
    raise exception 'party is { type, id }' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if jsonb_typeof(v_refs) is distinct from 'array' or jsonb_array_length(v_refs) not between 1 and 200 then
    raise exception 'source_refs is a list of 1 to 200 sources' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if jsonb_typeof(v_options) is distinct from 'object' then
    raise exception 'options is an object' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e loop
    if jsonb_typeof(v_ref) is distinct from 'object' or (v_ref ->> 'type') is null or (v_ref ->> 'type') not in ('order', 'shipment', 'time') then
      raise exception 'each source is an object with a type of order, shipment or time' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    end if;
    if (v_ref ->> 'type') = 'time' then
      null;
    elsif (v_ref ->> 'id') is null or (v_ref ->> 'id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'an order or shipment source needs an id' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    elsif (v_ref ->> 'type') = 'shipment' and false then
      raise exception 'this layout has no shipments with a subject to invoice' using errcode = '22023', hint = 'INVOICE_SOURCE_UNSUPPORTED';
    elsif v_ref -> 'lines' is not null and (jsonb_typeof(v_ref -> 'lines') is distinct from 'array' or (v_ref ->> 'type') <> 'order'
      or exists (select 1 from jsonb_array_elements(v_ref -> 'lines') w where jsonb_typeof(w) is distinct from 'object' or (w ->> 'id') is null
        or (w ->> 'quantity') is null or (w ->> 'quantity') !~ '^[0-9]{1,10}$' or (w ->> 'quantity')::numeric <= 0)) then
      raise exception 'lines is a list of { id, quantity } with a whole positive quantity, on an order source' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
    end if;
  end loop;
  if exists (select 1 from jsonb_array_elements(v_refs) e where e.value ->> 'type' in ('order', 'shipment') group by e.value ->> 'type', lower(e.value ->> 'id') having count(*) > 1) then
    raise exception 'each order or shipment is listed once; put every line of an order in its lines' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('invoice_sources:' || invoice_from_sources.tenant::text, 0));
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' in ('order', 'shipment') loop
    if (v_ref ->> 'type') = 'order' then
      if not exists (select 1 from "better_supabase"."orders" o where o."id" = (v_ref ->> 'id')::uuid and o."tenant_id" = invoice_from_sources.tenant) then
        raise exception 'no such order in this organization' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
      end if;
      if not exists (select 1 from "better_supabase"."orders" o where o."id" = (v_ref ->> 'id')::uuid and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected") then
        raise exception 'an order is invoiced once it is confirmed or paid and wasn''t invoiced at checkout' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
      end if;
    else
      if not exists (select 1 from "better_supabase"."shipments" sh where sh."id" = (v_ref ->> 'id')::uuid and sh."tenant_id" = invoice_from_sources.tenant) then
        raise exception 'no such shipment in this organization' using errcode = 'P0002', hint = 'INVOICE_SOURCE_NOT_FOUND';
      end if;
      if not exists (select 1 from "better_supabase"."shipments" sh where sh."id" = (v_ref ->> 'id')::uuid
        and sh."status" = 'delivered' and sh."subject_type" = 'order') then
        raise exception 'a shipment is invoiced once it is delivered and belongs to an order' using errcode = '55000', hint = 'INVOICE_SOURCE_NOT_READY';
      end if;
      null;
    end if;
  end loop;
  select coalesce(jsonb_agg(to_jsonb(c) order by c."sourceType", c.ref, c."sourceId", c.pos), '[]'::jsonb) into v_cand
  from (
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    r.ref, r.pos, r.title || ' (' || r.ref || ')' as description, q.qty, r.avail, r.requested,
    r.unit_amount as "unitAmount",
    (round(r.discount::numeric * (r.done + r.earlier + q.qty) / r.order_quantity) - round(r.discount::numeric * (r.done + r.earlier) / r.order_quantity))::bigint as "discountAmount",
    case when n.net > 0 then round(r.tax * 10000.0 / n.net)::integer else 0 end as "taxRateBps",
    r.tax_code_id as "taxCodeId", r.variant, r.billing_party as "billingParty", r.billing_party_id as "billingPartyId",
    r.billing_account_id as "billingAccountId", r.unit_cost as "unitCost", r.currency, r.tax_inclusive as "taxInclusive", r.buyer
  from (
    select x.*, coalesce(sum(x.want) over (partition by x.order_line order by x.source_type, x.source_id, x.source_line rows between unbounded preceding and 1 preceding), 0) as earlier
    from (select y.*, greatest(least(coalesce(y.requested, y.avail), y.avail), 0) as want from (
    select 'order'::text as source_type, o."id" as source_id, l."id" as source_line, l."id" as order_line,
      o."number"::text as ref, l."position" as pos, l."title" as title,
      greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end - l."quantity_returned", 0)::numeric - d.done as avail,
      want.qty as requested, d.done, l."quantity"::numeric as order_quantity, l."unit_amount" as unit_amount,
      l."discount" as discount, l."total" as total, l."tax" as tax, o."tax_inclusive" as tax_inclusive,
      l."tax_code_id" as tax_code_id, l."variant_id" as variant,
      l."billing_party" as billing_party,
      l."billing_party_id" as billing_party_id,
      l."billing_account_id" as billing_account_id,
      l."unit_cost" as unit_cost,
      o."currency"::text as currency, o."buyer" as buyer,
      greatest(least(l."quantity", greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end, coalesce((select sum(dl."quantity") from "better_supabase"."shipments" ds
        join "better_supabase"."shipment_lines" dl on dl."shipment_id" = ds."id" and dl."direction" = 'outbound'
        where ds."tenant_id" = o."tenant_id" and ds."subject_type" = 'order' and ds."subject_id" = o."id"::text
          and ds."status" = 'delivered' and dl."variant_id" = l."variant_id"), 0))) - l."quantity_returned", 0)::numeric - d.done as line_open
    from jsonb_array_elements(v_refs) r0(ref)
    join "better_supabase"."orders" o on r0.ref ->> 'type' = 'order' and o."id" = (r0.ref ->> 'id')::uuid and o."tenant_id" = invoice_from_sources.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected"
    join "better_supabase"."order_lines" l on l."order_id" = o."id"
    left join lateral (select sum((w ->> 'quantity')::numeric) as qty from jsonb_array_elements(r0.ref -> 'lines') w
      where (w ->> 'id')::uuid = l."id") want on true
    cross join lateral (select coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
      where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done) d
    where r0.ref -> 'lines' is null or want.qty is not null
    union all
    select 'shipment'::text, sh."id", sl."id", l."id",
      coalesce(sh."reference", sh."id"::text), l."position", l."title",
      least(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0),
        greatest(least(l."quantity", greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end, coalesce((select sum(dl."quantity") from "better_supabase"."shipments" ds
        join "better_supabase"."shipment_lines" dl on dl."shipment_id" = ds."id" and dl."direction" = 'outbound'
        where ds."tenant_id" = o."tenant_id" and ds."subject_type" = 'order' and ds."subject_id" = o."id"::text
          and ds."status" = 'delivered' and dl."variant_id" = l."variant_id"), 0))) - l."quantity_returned", 0)::numeric - d.done),
      null::numeric, d.done, l."quantity"::numeric, l."unit_amount",
      l."discount", l."total", l."tax", o."tax_inclusive",
      l."tax_code_id", l."variant_id",
      l."billing_party",
      l."billing_party_id",
      l."billing_account_id",
      l."unit_cost",
      o."currency"::text, o."buyer",
      greatest(least(l."quantity", greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end, coalesce((select sum(dl."quantity") from "better_supabase"."shipments" ds
        join "better_supabase"."shipment_lines" dl on dl."shipment_id" = ds."id" and dl."direction" = 'outbound'
        where ds."tenant_id" = o."tenant_id" and ds."subject_type" = 'order' and ds."subject_id" = o."id"::text
          and ds."status" = 'delivered' and dl."variant_id" = l."variant_id"), 0))) - l."quantity_returned", 0)::numeric - d.done
    from jsonb_array_elements(v_refs) r0(ref)
    join "better_supabase"."shipments" sh on r0.ref ->> 'type' = 'shipment' and sh."id" = (r0.ref ->> 'id')::uuid and sh."tenant_id" = invoice_from_sources.tenant
      and sh."status" = 'delivered' and sh."subject_type" = 'order'
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    join "better_supabase"."orders" o on o."id"::text = sh."subject_id" and o."tenant_id" = sh."tenant_id" and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected"
    join lateral (select x.* from "better_supabase"."order_lines" x where x."order_id" = o."id" and x."variant_id" = sl."variant_id"
      order by x."position", x."id" limit 1) l on true
    left join lateral (select null::numeric as qty) want on true
    cross join lateral (select coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
      where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done) d) y) x) r
  cross join lateral (select least(coalesce(r.requested, r.avail), r.avail, r.line_open - r.earlier) as qty) q
  cross join lateral (select case when r.tax_inclusive then r.total - r.tax else r.total end as net) n
  where q.qty > 0 or r.avail <= 0 or r.requested is not null) c;
  for v_ref in select e.value from jsonb_array_elements(v_refs) e where e.value ->> 'type' = 'time' loop
    v_time := "better_supabase"."time_lines_for_invoice"(invoice_from_sources.tenant, coalesce(v_ref -> 'scope', '{}'::jsonb), coalesce(coalesce(v_ref -> 'scope', '{}'::jsonb) ->> 'groupBy', 'subject'));
    v_cand := v_cand || coalesce((select jsonb_agg(jsonb_build_object(
        'sourceType', 'time', 'sourceId', null, 'description', x.value ->> 'description', 'qty', (x.value ->> 'quantity')::numeric,
        'avail', (x.value ->> 'quantity')::numeric, 'unitAmount', (x.value ->> 'unitAmount')::bigint, 'discountAmount', 0, 'taxRateBps', 0,
        'billingParty', 'customer', 'currency', x.value ->> 'currency', 'taxInclusive', false, 'entryIds', x.value -> 'entryIds')
        order by x.ordinality) from jsonb_array_elements(v_time) with ordinality x(value, ordinality)), '[]'::jsonb);
    v_time_seen := v_time_seen + 1;
  end loop;
  if v_time_seen > 1 and exists (
    select 1 from jsonb_array_elements(v_cand) e cross join lateral jsonb_array_elements_text(e.value -> 'entryIds') x(id)
    where e.value ->> 'sourceType' = 'time' group by x.id having count(*) > 1) then
    raise exception 'two time sources cover the same entry' using errcode = '22023', hint = 'INVOICE_SOURCE_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'requested' is not null
    and (e.value ->> 'requested')::numeric > (e.value ->> 'avail')::numeric and (e.value ->> 'avail')::numeric > 0) then
    raise exception 'a line is invoiced for more than is delivered and not yet invoiced' using errcode = '22023', hint = 'INVOICE_SOURCE_QUANTITY';
  end if;
  if exists (select 1 from jsonb_array_elements(v_cand) e where jsonb_typeof(e.value -> 'buyer') = 'object' and e.value -> 'buyer' ->> 'id' is not null
    and (e.value -> 'buyer' ->> 'id') is distinct from (invoice_from_sources.party ->> 'id')
    and (e.value ->> 'qty')::numeric > 0) then
    raise exception 'an order was placed by another buyer than the party' using errcode = '22023', hint = 'INVOICE_SOURCE_PARTY';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('type', r.value ->> 'type', 'id', r.value ->> 'id', 'reason', 'invoiced')), '[]'::jsonb) into v_skipped
  from jsonb_array_elements(v_refs) r
  where r.value ->> 'type' in ('order', 'shipment') and not exists (
    select 1 from jsonb_array_elements(v_cand) e where e.value ->> 'sourceId' = r.value ->> 'id' and (e.value ->> 'qty')::numeric > 0);
  for v_group in
    select distinct e.value ->> 'billingParty' as billing_party, e.value ->> 'billingPartyId' as billing_party_id,
      e.value ->> 'currency' as currency, (e.value ->> 'taxInclusive')::boolean as tax_inclusive
    from jsonb_array_elements(v_cand) e where (e.value ->> 'qty')::numeric > 0
    order by 1, 2 nulls first, 3, 4
  loop
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'description', e.value ->> 'description', 'quantity', (e.value ->> 'qty')::numeric,
        'unitAmount', (e.value ->> 'unitAmount'), 'discountAmount', (e.value ->> 'discountAmount'),
        'taxRateBps', (e.value ->> 'taxRateBps')::integer, 'taxCodeId', e.value ->> 'taxCodeId',
        'billingParty', e.value ->> 'billingParty', 'billingPartyId', e.value ->> 'billingPartyId',
        'billingAccountId', e.value ->> 'billingAccountId', 'unitCost', e.value ->> 'unitCost',
        'product', case when e.value ->> 'variant' is null then null else jsonb_build_object('type', 'product_variant', 'id', e.value ->> 'variant') end)) order by e.ordinality), jsonb_agg(e.value order by e.ordinality),
      coalesce(jsonb_agg(e.value -> 'entryIds') filter (where e.value ->> 'sourceType' = 'time'), '[]'::jsonb)
      into v_lines, v_group_rows, v_time_ids
    from jsonb_array_elements(v_cand) with ordinality e(value, ordinality)
    where (e.value ->> 'qty')::numeric > 0 and e.value ->> 'billingParty' = v_group.billing_party
      and e.value ->> 'billingPartyId' is not distinct from v_group.billing_party_id
      and e.value ->> 'currency' = v_group.currency and (e.value ->> 'taxInclusive')::boolean = v_group.tax_inclusive;
    select coalesce(jsonb_agg(z.id), '[]'::jsonb) into v_time_ids from (
      select distinct x.value as id from jsonb_array_elements(v_time_ids) g, jsonb_array_elements(g.value) x(value)) z;
    v_company := case when v_group.billing_party <> 'customer' and v_group.billing_party_id is not null
      then jsonb_build_object('type', invoice_from_sources.party ->> 'type', 'id', v_group.billing_party_id)
      else jsonb_build_object('type', invoice_from_sources.party ->> 'type', 'id', invoice_from_sources.party ->> 'id') end;
    v_attrs := (coalesce(v_options -> 'attrs', '{}'::jsonb) - 'origin' - 'currency' - 'company' - 'pricesIncludeTax')
      || jsonb_build_object('company', v_company, 'currency', v_group.currency,
        'title', coalesce(nullif(trim(v_options ->> 'title'), ''), nullif(trim(v_options -> 'attrs' ->> 'title'), ''), 'Delivered goods and services'))
      || case when v_group.tax_inclusive then jsonb_build_object('pricesIncludeTax', true) else '{}'::jsonb end;
    v_invoice := "better_supabase"."create_invoice"(invoice_from_sources.tenant, v_attrs, v_lines);
    insert into "better_supabase"."invoice_line_sources" ("tenant_id", "invoice_id", "position", "source", "source_id", "source_line_id", "order_line_id", "quantity")
    select invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, g.ordinality, g.value ->> 'sourceType', (g.value ->> 'sourceId')::uuid, (g.value ->> 'sourceLine')::uuid, (g.value ->> 'orderLine')::uuid, (g.value ->> 'qty')::numeric
    from jsonb_array_elements(v_group_rows) with ordinality g(value, ordinality)
    where g.value ->> 'sourceType' <> 'time';
    for v_link in
      select y."order_id"::text as id, jsonb_agg(jsonb_build_object('sourceLineId', z.line, 'quantity', z.quantity) order by y."position") as lines
      from (
        select (g.value ->> 'orderLine')::uuid as line, sum((g.value ->> 'qty')::numeric) as quantity
        from jsonb_array_elements(v_group_rows) g(value) where g.value ->> 'sourceType' <> 'time' group by 1
      ) z join "better_supabase"."order_lines" y on y."id" = z.line
      group by 1 order by 1
    loop
      perform "better_supabase"."record_document_flow"(invoice_from_sources.tenant, 'order', v_link.id, 'invoice', (v_invoice ->> 'id'), v_link.lines, 'copy', null);
    end loop;
    for v_link in
      select distinct g.value ->> 'sourceId' as id from jsonb_array_elements(v_group_rows) g(value) where g.value ->> 'sourceType' = 'shipment' order by 1
    loop
      perform "better_supabase"."record_document_flow"(invoice_from_sources.tenant, 'shipment', v_link.id, 'invoice', (v_invoice ->> 'id'), null, 'lineage', null);
    end loop;
    if jsonb_array_length(v_time_ids) > 0 then
      v_claimed := "better_supabase"."claim_time_for_invoice"(invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, v_time_ids);
      insert into "better_supabase"."invoice_line_sources" ("tenant_id", "invoice_id", "position", "source", "source_id", "quantity")
      select invoice_from_sources.tenant, (v_invoice ->> 'id')::uuid, g.ordinality, 'time', (x.value)::uuid,
        greatest(round(((c.value ->> 'seconds')::numeric) / 3600.0, 4), 0.0001)
      from jsonb_array_elements(v_group_rows) with ordinality g(value, ordinality)
      cross join lateral jsonb_array_elements_text(coalesce(g.value -> 'entryIds', '[]'::jsonb)) x(value)
      join jsonb_array_elements(v_claimed) c(value) on c.value ->> 'entryId' = x.value
      where g.value ->> 'sourceType' = 'time';
    end if;
    v_invoices := v_invoices || jsonb_build_array(v_invoice);
  end loop;
  return jsonb_build_object('invoices', v_invoices, 'skipped', v_skipped);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_status_history (
  subject_type text,
  subject_id   text,
  before       timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  before_id    text                     DEFAULT NULL::text,
  max_rows     integer                  DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if list_status_history.subject_type in ('purchase_order', 'purchase_requisition', 'transfer', 'stock_count', 'order', 'fulfillment', 'order_payment', 'order_refund', 'return', 'cart', 'quote', 'invoice', 'application', 'job_opening', 'employee', 'billing_charge', 'hours_approval', 'work_order', 'dispatch_booking', 'shipment', 'contract', 'contract_obligation', 'shift', 'shift_assignment', 'shift_swap', 'accounting_entry', 'payment_batch', 'payment_batch_item', 'bank_transaction', 'payroll_run', 'rfq', 'rfq_quote', 'rfq_supplier', 'time_rule_run', 'payment', 'payment_refund', 'payment_dispute', 'payment_mandate') then
      if not better_supabase.bsb_record_visible(case list_status_history.subject_type when 'purchase_order' then '"better_supabase"."purchase_orders"' when 'purchase_requisition' then '"better_supabase"."purchase_requisitions"' when 'transfer' then '"better_supabase"."stock_transfers"' when 'stock_count' then '"better_supabase"."stock_counts"' when 'order' then '"better_supabase"."orders"' when 'fulfillment' then '"better_supabase"."order_fulfillments"' when 'order_payment' then '"better_supabase"."order_payments"' when 'order_refund' then '"better_supabase"."order_refunds"' when 'return' then '"better_supabase"."order_returns"' when 'cart' then '"better_supabase"."carts"' when 'quote' then '"better_supabase"."quotes"' when 'invoice' then '"better_supabase"."invoices"' when 'application' then '"better_supabase"."applications"' when 'job_opening' then '"better_supabase"."job_openings"' when 'employee' then '"better_supabase"."employees"' when 'billing_charge' then '"better_supabase"."billing_charges"' when 'hours_approval' then '"better_supabase"."hours_approvals"' when 'work_order' then '"better_supabase"."work_orders"' when 'dispatch_booking' then '"better_supabase"."dispatch_bookings"' when 'shipment' then '"better_supabase"."shipments"' when 'contract' then '"better_supabase"."contracts"' when 'contract_obligation' then '"better_supabase"."contract_obligations"' when 'shift' then '"better_supabase"."shifts"' when 'shift_assignment' then '"better_supabase"."shift_assignments"' when 'shift_swap' then '"better_supabase"."shift_swaps"' when 'accounting_entry' then '"better_supabase"."accounting_entries"' when 'payment_batch' then '"better_supabase"."payment_batches"' when 'payment_batch_item' then '"better_supabase"."payment_batch_items"' when 'bank_transaction' then '"better_supabase"."bank_transactions"' when 'payroll_run' then '"better_supabase"."payroll_runs"' when 'rfq' then '"better_supabase"."rfqs"' when 'rfq_quote' then '"better_supabase"."rfq_quotes"' when 'rfq_supplier' then '"better_supabase"."rfq_suppliers"' when 'time_rule_run' then '"better_supabase"."time_rule_runs"' when 'payment' then '"better_supabase"."payments"' when 'payment_refund' then '"better_supabase"."payment_refunds"' when 'payment_dispute' then '"better_supabase"."payment_disputes"' when 'payment_mandate' then '"better_supabase"."payment_mandates"' end, case list_status_history.subject_type when 'purchase_order' then 'id' when 'purchase_requisition' then 'id' when 'transfer' then 'id' when 'stock_count' then 'id' when 'order' then 'id' when 'fulfillment' then 'id' when 'order_payment' then 'id' when 'order_refund' then 'id' when 'return' then 'id' when 'cart' then 'id' when 'quote' then 'id' when 'invoice' then 'id' when 'application' then 'id' when 'job_opening' then 'id' when 'employee' then 'id' when 'billing_charge' then 'id' when 'hours_approval' then 'id' when 'work_order' then 'id' when 'dispatch_booking' then 'id' when 'shipment' then 'id' when 'contract' then 'id' when 'contract_obligation' then 'id' when 'shift' then 'id' when 'shift_assignment' then 'id' when 'shift_swap' then 'id' when 'accounting_entry' then 'id' when 'payment_batch' then 'id' when 'payment_batch_item' then 'id' when 'bank_transaction' then 'id' when 'payroll_run' then 'id' when 'rfq' then 'id' when 'rfq_quote' then 'id' when 'rfq_supplier' then 'id' when 'time_rule_run' then 'id' when 'payment' then 'id' when 'payment_refund' then 'id' when 'payment_dispute' then 'id' when 'payment_mandate' then 'id' end, list_status_history.subject_id) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = list_status_history.subject_type
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
  end if;
  case list_status_history.subject_type
    when 'work_item' then
      if not exists (select 1 from "better_supabase"."work_items" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'work_item'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'change_request' then
      if not exists (select 1 from "public"."change_requests" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'change_request'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'drive_node' then
      if not exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'drive_node'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'warranty_claim' then
      if not exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'warranty_claim'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    when 'subscription' then
      if not exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (list_status_history.subject_id)::uuid) then
        raise exception 'no such record, or the caller can''t see it' using errcode = 'P0002', hint = 'STATE_SUBJECT_NOT_FOUND';
      end if;
      perform "better_supabase"."record_subject_read"(list_status_history.subject_type, list_status_history.subject_id, null, 'state-machine', 'list_status_history');
      return coalesce((
        select jsonb_agg(jsonb_build_object('id', r.id, 'from', r.from_status, 'to', r.to_status,
          'actorId', r.actor, 'actorName', r."actorName", 'actorEmail', r."actorEmail", 'ip', r.ip, 'userAgent', r."userAgent",
          'reason', r.reason, 'createdAt', r.created_at) order by r.created_at desc, r.id collate "C" desc)
        from (select h."id"::text as id, h."from_status" as from_status, h."to_status" as to_status,
          h."actor_id"::text as actor, h."actor_name"::text as "actorName", h."actor_email"::text as "actorEmail", regexp_replace(h."ip_address"::text, '/(32|128)$', '') as "ip", h."user_agent"::text as "userAgent", h."reason" as reason, h."created_at" as created_at
        from "better_supabase"."status_history" h
        where h."subject_type" = 'subscription'
          and h."subject_id" = list_status_history.subject_id
          and (list_status_history.before is null or (h."created_at", h."id"::text collate "C") < (list_status_history.before, coalesce(list_status_history.before_id, '')))
        order by h."created_at" desc, h."id" desc
        limit least(greatest(coalesce(list_status_history.max_rows, 50), 1), 500)) r
      ), '[]'::jsonb);
    else
      raise exception 'unknown subject' using errcode = '22023', hint = 'STATE_MACHINE_UNKNOWN';
  end case;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.matching_rules (
  tenant       uuid,
  subject_type text,
  trigger      text,
  subject      jsonb,
  time_zone    text  DEFAULT 'UTC'::text,
  old_subject  jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_fields jsonb;
  v_rule "better_supabase"."automations";
  v_result jsonb;
  v_from jsonb;
  v_matches jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', matching_rules.tenant, 'automations.read'), false)) then
    raise exception 'You may not read this organization''s rules' using errcode = '42501', hint = 'AUTOMATION_FORBIDDEN';
  end if;
  v_fields := "better_supabase"."rule_field_map"(matching_rules.subject_type);
  for v_rule in
    select * from "better_supabase"."automations" x
    where x."tenant_id" = matching_rules.tenant and x."subject_type" = matching_rules.subject_type
      and x."trigger" in (matching_rules.trigger, regexp_replace(matching_rules.trigger, '(\.status_changed):.*$', '\1')) and x."enabled" and x."timing" is null
    order by x."rank" collate "C"
  loop
    v_result := "better_supabase"."rule_evaluate"(v_rule."conditions", matching_rules.subject, v_fields, coalesce(matching_rules.time_zone, 'UTC'), now());
    v_from := "better_supabase"."rule_from_evaluate"(v_rule."from_conditions", matching_rules.old_subject, v_fields, coalesce(matching_rules.time_zone, 'UTC'), now());
    v_result := jsonb_build_object('matched', (v_result ->> 'matched')::boolean and (v_from ->> 'matched')::boolean, 'results', (v_result -> 'results') || (v_from -> 'results'));
    if (v_result ->> 'matched')::boolean then
      v_matches := v_matches || jsonb_build_array(jsonb_build_object('rule', jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'subjectType', v_rule."subject_type", 'trigger', v_rule."trigger", 'name', v_rule."name", 'description', v_rule."description", 'conditions', v_rule."conditions", 'actions', v_rule."actions", 'enabled', v_rule."enabled", 'stopProcessing', v_rule."stop_processing", 'rank', v_rule."rank", 'version', v_rule."version", 'createdBy', v_rule."created_by", 'updatedBy', v_rule."updated_by", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at", 'defaultKey', v_rule."default_key", 'fromConditions', v_rule."from_conditions", 'timing', v_rule."timing", 'activatedAt', v_rule."activated_at"), 'results', v_result -> 'results'));
      exit when v_rule."stop_processing";
    end if;
  end loop;
  return v_matches;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.order_transition (
  p_order uuid,
  p_to    text
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text;
begin
  select x."status" into v_from from "better_supabase"."orders" x where x."id" = p_order for update;
  if v_from = p_to then
    return v_from;
  end if;
  if (case v_from || '>' || p_to when 'draft>confirmed' then 'confirm' when 'pending_payment>on_hold' then 'hold' when 'confirmed>on_hold' then 'hold' when 'on_hold>pending_payment' then 'release' when 'on_hold>confirmed' then 'release_confirmed' when 'pending_payment>paid' then 'pay' when 'confirmed>paid' then 'pay' when 'confirmed>fulfilled' then 'fulfill' when 'paid>fulfilled' then 'fulfill' when 'fulfilled>paid' then 'unfulfill' when 'fulfilled>completed' then 'complete' when 'draft>cancelled' then 'cancel' when 'pending_payment>cancelled' then 'cancel' when 'confirmed>cancelled' then 'cancel' when 'on_hold>cancelled' then 'cancel' when 'paid>refunded' then 'refund' when 'fulfilled>refunded' then 'refund' when 'completed>refunded' then 'refund' end) is null then
    raise exception 'the order can''t move to this status' using errcode = '55000', hint = 'ORDERS_TRANSITION_INVALID';
  end if;
  update "better_supabase"."orders" x set "status" = p_to, "updated_at" = now(),
    "paid_at" = case when p_to = 'paid' then coalesce(x."paid_at", now()) else x."paid_at" end,
    "fulfilled_at" = case when p_to = 'fulfilled' then now() when p_to = 'paid' then null else x."fulfilled_at" end,
    "completed_at" = case when p_to = 'completed' then now() else x."completed_at" end,
    "cancelled_at" = case when p_to = 'cancelled' then now() else x."cancelled_at" end
  where x."id" = p_order;
  return v_from;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_accounting_entry_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('accounting_entry.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'accounting_entry', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>posted' then 'post' when 'posted>reversed' then 'reverse' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'accounting-entries/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/accounting');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'accounting_entry', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_application_state()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."state"::text;
  v_to text := new."state"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('application.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'application', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'active>hired' then 'hire' when 'rejected>hired' then 'hire' when 'withdrawn>hired' then 'hire' when 'active>rejected' then 'reject' when 'hired>rejected' then 'reject' when 'withdrawn>rejected' then 'reject' when 'active>withdrawn' then 'withdraw' when 'hired>withdrawn' then 'withdraw' when 'rejected>withdrawn' then 'withdraw' when 'hired>active' then 'reopen' when 'rejected>active' then 'reopen' when 'withdrawn>active' then 'reopen' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'applications/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/hiring');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'application', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_bank_transaction_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('bank_transaction.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'bank_transaction', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'unmatched>matched' then 'match' when 'matched>unmatched' then 'unmatch' when 'unmatched>ignored' then 'ignore' when 'ignored>unmatched' then 'restore' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'bank-transactions/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/banking');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'bank_transaction', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_billing_charge_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('billing_charge.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'billing_charge', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'approved>invoiced' then 'invoice' when 'invoiced>approved' then 'release' when 'pending>voided' then 'void' when 'approved>voided' then 'void' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'charges/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/billable-time');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'billing_charge', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_cart_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('cart.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'cart', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'open>converted' then 'convert' when 'open>abandoned' then 'abandon' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'carts/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/orders');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'cart', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_contract_obligation_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'contract_obligation', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_contract_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'contract', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_dispatch_booking_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'dispatch_booking', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_employee_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('employee.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'employee', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'preboarding>active' then 'activate' when 'on_leave>active' then 'activate' when 'offboarded>active' then 'activate' when 'preboarding>on_leave' then 'start_leave' when 'active>on_leave' then 'start_leave' when 'offboarded>on_leave' then 'start_leave' when 'active>preboarding' then 'preboard' when 'on_leave>preboarding' then 'preboard' when 'offboarded>preboarding' then 'preboard' when 'preboarding>offboarded' then 'offboard' when 'active>offboarded' then 'offboard' when 'on_leave>offboarded' then 'offboard' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), ''), 'userId', new."user_id"), 'employees/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/employees');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'employee', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_fulfillment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('fulfillment.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'fulfillment', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>shipped' then 'ship' when 'shipped>delivered' then 'deliver' when 'pending>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'fulfillments/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/orders');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'fulfillment', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_hours_approval_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('hours_approval.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'hours_approval', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'pending>rejected' then 'reject' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'hours-approvals/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/billable-time');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'hours_approval', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_invoice_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('invoice.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'invoice', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>issued' then 'issue' when 'issued>partially_paid' then 'part_pay' when 'uncollectible>partially_paid' then 'part_pay' when 'issued>paid' then 'pay' when 'partially_paid>paid' then 'pay' when 'uncollectible>paid' then 'pay' when 'partially_paid>issued' then 'reopen' when 'paid>issued' then 'reopen' when 'paid>partially_paid' then 'part_reopen' when 'draft>void' then 'void' when 'issued>void' then 'void' when 'issued>uncollectible' then 'write_off' when 'partially_paid>uncollectible' then 'write_off' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'invoices/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/invoices');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'invoice', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_job_opening_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('job_opening.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'job_opening', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>open' then 'open' when 'closed>open' then 'open' when 'draft>closed' then 'close' when 'open>closed' then 'close' when 'open>draft' then 'unpublish' when 'closed>draft' then 'unpublish' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'jobs/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/hiring');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'job_opening', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_order_payment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('order_payment.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'order_payment', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'processing>requires_action' then 'require_action' when 'authorized>requires_action' then 'require_action' when 'requires_action>processing' then 'process' when 'authorized>processing' then 'process' when 'requires_action>authorized' then 'authorize' when 'processing>authorized' then 'authorize' when 'requires_action>succeeded' then 'succeed' when 'processing>succeeded' then 'succeed' when 'authorized>succeeded' then 'succeed' when 'failed>succeeded' then 'succeed' when 'cancelled>succeeded' then 'succeed' when 'requires_action>failed' then 'fail' when 'processing>failed' then 'fail' when 'authorized>failed' then 'fail' when 'succeeded>failed' then 'fail' when 'cancelled>failed' then 'fail' when 'requires_action>cancelled' then 'cancel' when 'processing>cancelled' then 'cancel' when 'authorized>cancelled' then 'cancel' when 'succeeded>cancelled' then 'cancel' when 'failed>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'order-payments/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/orders');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'order_payment', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_order_refund_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('order_refund.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'order_refund', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>succeeded' then 'succeed' when 'pending>failed' then 'fail' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'order-refunds/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/orders');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'order_refund', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_order_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('order.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'order', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>confirmed' then 'confirm' when 'pending_payment>on_hold' then 'hold' when 'confirmed>on_hold' then 'hold' when 'on_hold>pending_payment' then 'release' when 'on_hold>confirmed' then 'release_confirmed' when 'pending_payment>paid' then 'pay' when 'confirmed>paid' then 'pay' when 'confirmed>fulfilled' then 'fulfill' when 'paid>fulfilled' then 'fulfill' when 'fulfilled>paid' then 'unfulfill' when 'fulfilled>completed' then 'complete' when 'draft>cancelled' then 'cancel' when 'pending_payment>cancelled' then 'cancel' when 'confirmed>cancelled' then 'cancel' when 'on_hold>cancelled' then 'cancel' when 'paid>refunded' then 'refund' when 'fulfilled>refunded' then 'refund' when 'completed>refunded' then 'refund' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'orders/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/orders');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'order', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment (
  order_id  uuid,
  provider  text,
  reference text,
  status    text,
  currency  text,
  amount    bigint,
  captured  bigint DEFAULT 0,
  refunded  bigint DEFAULT 0
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_order record;
  v_line record;
  v_id uuid := record_payment.order_id;
  v_paid bigint;
  v_newly boolean := false;
  v_seq bigint;
  v_number text;
  v_invoice jsonb;
  v_claims text;
  -- Stripe and the provider interface spell it canceled.
  v_status text := case record_payment.status when 'canceled' then 'cancelled' else record_payment.status end;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'only the service role can do this' using errcode = '42501', hint = 'ORDERS_FORBIDDEN';
  end if;
  if v_id is null then
    select x."order_id" into v_id from "better_supabase"."order_payments" x
    where x."provider" = record_payment.provider and x."reference" = record_payment.reference;
  end if;
  select x."id" as id, x."tenant_id" as tenant, x."number" as number, x."customer_id" as customer, x."status" as status, x."currency" as currency, x."total" as total, x."paid_total" as paid_total, x."refunded_total" as refunded_total, x."tax_total" as tax_total, x."tax_inclusive" as tax_inclusive, x."invoice_number" as invoice_number, x."placed_at" as placed_at into v_order from "better_supabase"."orders" x where x."id" = v_id for update;
  if not found then
    raise exception 'order not found' using errcode = 'P0002', hint = 'ORDERS_ORDER_NOT_FOUND';
  end if;
  if v_status is null or v_status not in ('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled') then
    raise exception 'unknown payment status' using errcode = '22023', hint = 'ORDERS_PAYMENT_STATUS_INVALID';
  end if;
  if record_payment.currency is distinct from v_order.currency then
    raise exception 'the payment is in another currency than the order' using errcode = '22023', hint = 'ORDERS_CURRENCY_MISMATCH';
  end if;
  if coalesce(record_payment.amount, -1) < 0 or coalesce(record_payment.captured, 0) < 0 or coalesce(record_payment.refunded, 0) < 0 then
    raise exception 'payment amounts are zero or more' using errcode = '22023', hint = 'ORDERS_AMOUNT_INVALID';
  end if;
  insert into "better_supabase"."order_payments" as x ("tenant_id", "order_id", "provider", "reference", "status", "currency",
    "amount", "captured", "refunded")
  values (v_order.tenant, v_order.id, record_payment.provider, record_payment.reference, v_status, record_payment.currency,
    record_payment.amount, coalesce(record_payment.captured, 0), coalesce(record_payment.refunded, 0))
  on conflict ("provider", "reference") do update set
    "status" = case when x."status" in ('succeeded', 'failed', 'cancelled') and excluded."status" not in ('succeeded', 'failed', 'cancelled') then x."status" else excluded."status" end,
    "amount" = excluded."amount",
    "captured" = greatest(x."captured", excluded."captured"),
    "refunded" = greatest(x."refunded", excluded."refunded"),
    "updated_at" = now()
  where x."order_id" = excluded."order_id";
  if not found then
    raise exception 'this payment reference belongs to another order' using errcode = '23505', hint = 'ORDERS_PAYMENT_CONFLICT';
  end if;
  select coalesce(sum(x."captured"), 0) into v_paid from "better_supabase"."order_payments" x
  where x."order_id" = v_order.id and x."status" = 'succeeded';
  update "better_supabase"."orders" x set "paid_total" = v_paid, "updated_at" = now() where x."id" = v_order.id;
  if v_order.status::text in ('pending_payment', 'confirmed') and v_paid >= v_order.total then
    perform "better_supabase"."order_transition"(v_order.id, 'paid');
    if not better_supabase.import_run() is not null then
    for v_line in
      select x."id" as id, x."variant_id" as variant, x."quantity" as quantity,
        x."location_id" as location, x."reservation_id" as reservation
      from "better_supabase"."order_lines" x
      where x."order_id" = v_order.id and x."reservation_id" is not null
      order by x."position"
    loop
      begin
        v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  perform "better_supabase"."commit_reservation"(v_line.reservation);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
      exception when sqlstate '55000' then
        begin
          v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  perform "better_supabase"."release_reservation"(v_line.reservation);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
          perform "better_supabase"."move_stock"(v_order.tenant, v_line.variant, v_line.location, -v_line.quantity, 'sale', 'order', v_order.id::text, null, null);
        exception when sqlstate '23514' then
          update "better_supabase"."order_lines" x set "backordered" = true where x."id" = v_line.id;
        end;
      end;
    end loop;
    end if;
    v_invoice := "better_supabase"."create_invoice"(v_order.tenant,
      jsonb_build_object('title', replace('Order {number}', '{number}', v_order.number::text), 'currency', v_order.currency, 'termsDays', 0,
        'origin', jsonb_build_object('type', 'order', 'id', v_order.id::text)),
      (select coalesce(jsonb_agg(jsonb_build_object(
      'description', case when l."quantity" = 1 then l."title" else l."title" || ' x ' || l."quantity"::text end,
      'quantity', 1, 'unitAmount', (l."total" - l."tax")::text, 'currency', v_order.currency,
      'taxRateBps', case when (l."total" - l."tax") > 0 then round(l."tax" * 10000.0 / (l."total" - l."tax"))::integer else 0 end,
      'product', case when l."variant_id" is null then null else jsonb_build_object('type', 'product_variant', 'id', l."variant_id"::text) end)
      order by l."position"), '[]'::jsonb)
    from "better_supabase"."order_lines" l where l."order_id" = v_order.id)
    || (select case when x."shipping_total" > 0 then jsonb_build_array(jsonb_build_object('description', 'Shipping', 'quantity', 1, 'unitAmount', x."shipping_total"::text, 'currency', v_order.currency)) else '[]'::jsonb end
    from "better_supabase"."orders" x where x."id" = v_order.id));
    v_invoice := "better_supabase"."issue_invoice"((v_invoice ->> 'id')::uuid, current_date);
    v_invoice := "better_supabase"."record_invoice_payment"((v_invoice ->> 'id')::uuid, (v_invoice ->> 'total')::bigint,
      v_order.currency, now(), 'order', 'order:' || v_order.id::text);
    v_number := v_invoice ->> 'identifier';
    update "better_supabase"."orders" x set "invoice_number" = v_number, "invoice_sequence" = v_seq, "invoiced_at" = now()
    where x."id" = v_order.id;
    perform "better_supabase".emit_event('order.paid', jsonb_build_object('organizationId', v_order.tenant, 'subjectType', 'order', 'subjectId', v_order.id::text, 'id', v_order.id, 'number', v_order.number, 'customerId', v_order.customer, 'currency', v_order.currency, 'total', v_order.total::text, 'units', (select coalesce(sum(l."quantity"), 0)::text from "better_supabase"."order_lines" l where l."order_id" = v_order.id), 'invoiceNumber', v_number), 'orders/' || v_order.id::text, (v_order.tenant)::text, 'order.paid:' || v_order.id::text, 'better-supabase/orders');
    v_newly := true;
  end if;
  return jsonb_build_object('orderId', v_order.id, 'status', (select x."status" from "better_supabase"."orders" x where x."id" = v_order.id),
    'paidTotal', v_paid::text, 'newlyPaid', v_newly,
    'invoiceNumber', coalesce(v_number, v_order.invoice_number), 'invoiceId', v_invoice ->> 'id');
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment_batch_item_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payment_batch_item.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payment_batch_item', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'open>posted' then 'post' when 'posted>paid' then 'pay' when 'paid>posted' then 'unpay' when 'open>cancelled' then 'cancel' when 'posted>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payment-batch-items/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/banking');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_batch_item', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment_batch_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payment_batch.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payment_batch', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>posted' then 'post' when 'posted>reconciled' then 'reconcile' when 'reconciled>posted' then 'unreconcile' when 'draft>cancelled' then 'cancel' when 'posted>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payment-batches/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/banking');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_batch', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment_dispute_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payment_dispute.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payment_dispute', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'needs_response>under_review' then 'review' when 'under_review>needs_response' then 'ask' when 'needs_response>won' then 'win' when 'under_review>won' then 'win' when 'needs_response>lost' then 'lose' when 'under_review>lost' then 'lose' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payment-disputes/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/payments');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_dispute', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment_mandate_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payment_mandate.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payment_mandate', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>active' then 'activate' when 'pending>revoked' then 'revoke' when 'active>revoked' then 'revoke' when 'active>completed' then 'complete' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payment-mandates/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/payments');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_mandate', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment_refund_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payment_refund.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payment_refund', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>succeeded' then 'succeed' when 'pending>failed' then 'fail' when 'pending>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payment-refunds/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/payments');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_refund', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payment.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payment', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'processing>requires_action' then 'require_action' when 'authorized>requires_action' then 'require_action' when 'failed>requires_action' then 'require_action' when 'requires_action>processing' then 'process' when 'authorized>processing' then 'process' when 'failed>processing' then 'process' when 'requires_action>authorized' then 'authorize' when 'processing>authorized' then 'authorize' when 'failed>authorized' then 'authorize' when 'requires_action>succeeded' then 'succeed' when 'processing>succeeded' then 'succeed' when 'authorized>succeeded' then 'succeed' when 'failed>succeeded' then 'succeed' when 'requires_action>failed' then 'fail' when 'processing>failed' then 'fail' when 'authorized>failed' then 'fail' when 'requires_action>cancelled' then 'cancel' when 'processing>cancelled' then 'cancel' when 'authorized>cancelled' then 'cancel' when 'failed>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payments/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/payments');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_payroll_run_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('payroll_run.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'payroll_run', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>exported' then 'export' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'payroll-runs/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/payroll-export');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payroll_run', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_purchase_order_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('purchase_order.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'purchase_order', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>ordered' then 'place' when 'ordered>partially_received' then 'part_receive' when 'ordered>received' then 'receive' when 'partially_received>received' then 'receive' when 'draft>cancelled' then 'cancel' when 'ordered>cancelled' then 'cancel' when 'partially_received>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'purchase-orders/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/inventory');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'purchase_order', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_purchase_requisition_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('purchase_requisition.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'purchase_requisition', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'pending>rejected' then 'reject' when 'approved>ordered' then 'order' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'purchase-requisitions/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/inventory');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'purchase_requisition', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_quote_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('quote.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'quote', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>sent' then 'send' when 'changes_requested>sent' then 'send' when 'rejected>sent' then 'send' when 'withdrawn>sent' then 'send' when 'expired>sent' then 'send' when 'sent>viewed' then 'view' when 'sent>accepted' then 'accept' when 'viewed>accepted' then 'accept' when 'sent>rejected' then 'reject' when 'viewed>rejected' then 'reject' when 'sent>changes_requested' then 'request_changes' when 'viewed>changes_requested' then 'request_changes' when 'sent>expired' then 'expire' when 'viewed>expired' then 'expire' when 'sent>draft' then 'revise' when 'viewed>draft' then 'revise' when 'rejected>draft' then 'revise' when 'changes_requested>draft' then 'revise' when 'expired>draft' then 'revise' when 'withdrawn>draft' then 'revise' when 'draft>withdrawn' then 'withdraw' when 'sent>withdrawn' then 'withdraw' when 'viewed>withdrawn' then 'withdraw' when 'changes_requested>withdrawn' then 'withdraw' when 'expired>withdrawn' then 'withdraw' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'quotes/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/quotes');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'quote', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_return_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('return.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'return', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'requested>received' then 'receive' when 'requested>rejected' then 'reject' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'returns/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/orders');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'return', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_rfq_quote_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('rfq_quote.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'rfq_quote', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'withdrawn>submitted' then 'resubmit' when 'submitted>withdrawn' then 'withdraw' when 'submitted>awarded' then 'award' when 'submitted>rejected' then 'reject' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'rfq-quotes/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/rfqs');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'rfq_quote', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_rfq_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('rfq.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'rfq', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>open' then 'open' when 'open>closed' then 'close' when 'open>awarded' then 'award' when 'closed>awarded' then 'award' when 'draft>cancelled' then 'cancel' when 'open>cancelled' then 'cancel' when 'closed>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'rfqs/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/rfqs');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'rfq', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_rfq_supplier_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('rfq_supplier.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'rfq_supplier', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'invited>quoted' then 'quote' when 'invited>declined' then 'decline' when 'quoted>invited' then 'withdraw' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'rfq-suppliers/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/rfqs');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'rfq_supplier', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_shift_assignment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('shift_assignment.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'shift_assignment', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'requested>assigned' then 'assign' when 'released>assigned' then 'assign' when 'released>requested' then 'request' when 'assigned>released' then 'release' when 'requested>released' then 'release' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'shift-assignments/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/shifts');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'shift_assignment', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_shift_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('shift.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'shift', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>published' then 'publish' when 'draft>canceled' then 'cancel' when 'published>canceled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'shifts/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/shifts');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'shift', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_shift_swap_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('shift_swap.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'shift_swap', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'pending>approved' then 'approve' when 'pending>rejected' then 'reject' when 'pending>canceled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'shift-swaps/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/shifts');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'shift_swap', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_shipment_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'shipment', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_stock_count_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('stock_count.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'stock_count', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'open>posted' then 'post' when 'open>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'stock-counts/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/inventory');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'stock_count', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_time_rule_run_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('time_rule_run.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'time_rule_run', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'applied>reversed' then 'reverse' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'time-rule-runs/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/time-rules');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'time_rule_run', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_tracking_events (
  shipment_id uuid,
  events      jsonb,
  source      text  DEFAULT 'manual'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_ship "better_supabase"."shipments"%rowtype;
  v_count integer;
  v_status text;
  v_at timestamptz;
  v_from text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ship from "better_supabase"."shipments" x where x."id" = record_tracking_events.shipment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_ship."tenant_id", 'shipments.manage'), false)) then
    raise exception 'shipment not found' using errcode = 'P0002', hint = 'SHIPMENT_NOT_FOUND';
  end if;
  if v_ship."tracking_number" is null then
    raise exception 'a shipment gets tracking events once it has a label' using errcode = '55000', hint = 'SHIPMENT_NOT_LABELED';
  end if;
  if record_tracking_events.source is null or record_tracking_events.source not in ('carrier', 'manual') then
    raise exception 'the source is carrier or manual' using errcode = '22023', hint = 'SHIPMENT_TRACKING_INVALID';
  end if;
  if jsonb_typeof(record_tracking_events.events) is distinct from 'array' or jsonb_array_length(record_tracking_events.events) > 500 then
    raise exception 'pass the tracking events as an array of at most 500' using errcode = '22023', hint = 'SHIPMENT_TRACKING_INVALID';
  end if;
  begin
    with inserted as (
      insert into "better_supabase"."shipment_tracking_events" ("tenant_id", "shipment_id", "external_id", "status", "occurred_at", "description", "location", "source")
      select v_ship."tenant_id", v_ship."id", i ->> 'id', i ->> 'status', (i ->> 'occurredAt')::timestamptz, nullif(i ->> 'description', ''), nullif(i ->> 'location', ''), record_tracking_events.source
      from jsonb_array_elements(record_tracking_events.events) i
      on conflict ("shipment_id", "external_id") do nothing
      returning 1
    )
    select count(*)::integer into v_count from inserted;
  exception when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'each tracking event needs an id, a known status and an ISO 8601 occurredAt' using errcode = '22023', hint = 'SHIPMENT_TRACKING_INVALID';
  end;
  select t."status", t."occurred_at" into v_status, v_at
    from "better_supabase"."shipment_tracking_events" t
    where t."shipment_id" = v_ship."id"
    order by t."occurred_at" desc, array_position(array['label_created', 'in_transit', 'out_for_delivery', 'delivered', 'exception', 'returned']::text[], t."status") desc
    limit 1;
  if v_status is not null and v_ship."status" <> 'cancelled' and v_status <> v_ship."status" then
    v_from := v_ship."status";
    update "better_supabase"."shipments" x set
      "status" = v_status,
      "delivered_at" = case when v_status = 'delivered' then v_at end,
      "updated_at" = now()
    where x."id" = v_ship."id"
    returning * into v_ship;
    perform "better_supabase".emit_event('shipment.status_changed', jsonb_build_object('organizationId', v_ship."tenant_id"::text, 'id', v_ship."id", 'from', v_from, 'to', v_ship."status", 'transition', (case v_from || '>' || v_ship."status"::text when 'draft>label_created' then 'label' when 'in_transit>label_created' then 'label' when 'out_for_delivery>label_created' then 'label' when 'delivered>label_created' then 'label' when 'exception>label_created' then 'label' when 'returned>label_created' then 'label' when 'draft>in_transit' then 'move' when 'label_created>in_transit' then 'move' when 'out_for_delivery>in_transit' then 'move' when 'delivered>in_transit' then 'move' when 'exception>in_transit' then 'move' when 'returned>in_transit' then 'move' when 'draft>out_for_delivery' then 'take_out' when 'label_created>out_for_delivery' then 'take_out' when 'in_transit>out_for_delivery' then 'take_out' when 'delivered>out_for_delivery' then 'take_out' when 'exception>out_for_delivery' then 'take_out' when 'returned>out_for_delivery' then 'take_out' when 'draft>delivered' then 'deliver' when 'label_created>delivered' then 'deliver' when 'in_transit>delivered' then 'deliver' when 'out_for_delivery>delivered' then 'deliver' when 'exception>delivered' then 'deliver' when 'returned>delivered' then 'deliver' when 'draft>exception' then 'hold_up' when 'label_created>exception' then 'hold_up' when 'in_transit>exception' then 'hold_up' when 'out_for_delivery>exception' then 'hold_up' when 'delivered>exception' then 'hold_up' when 'returned>exception' then 'hold_up' when 'draft>returned' then 'return' when 'label_created>returned' then 'return' when 'in_transit>returned' then 'return' when 'out_for_delivery>returned' then 'return' when 'delivered>returned' then 'return' when 'exception>returned' then 'return' when 'draft>cancelled' then 'cancel' when 'label_created>cancelled' then 'cancel' end), 'trackingNumber', v_ship."tracking_number"), 'shipments/' || v_ship."id"::text, (v_ship."tenant_id")::text, null, 'better-supabase/shipments');
  end if;
  return jsonb_build_object('recorded', v_count, 'shipment', jsonb_build_object('id', v_ship."id", 'organizationId', v_ship."tenant_id"::text, 'reference', v_ship."reference", 'status', v_ship."status", 'from', v_ship."from_address", 'to', v_ship."to_address", 'direction', v_ship."direction", 'fromLocationId', v_ship."from_location_id", 'subjectType', v_ship."subject_type", 'subjectId', v_ship."subject_id", 'carrier', v_ship."carrier", 'service', v_ship."service", 'trackingNumber', v_ship."tracking_number", 'trackingUrl', v_ship."tracking_url", 'labelId', v_ship."label_id", 'labelUrl', v_ship."label_url", 'labelFormat', v_ship."label_format", 'labelCost', v_ship."label_cost"::text, 'currency', v_ship."currency", 'labeledAt', v_ship."labeled_at", 'deliveredAt', v_ship."delivered_at", 'deliveredTo', v_ship."delivered_to", 'proofReference', v_ship."proof_reference", 'proofAttachmentId', v_ship."proof_attachment_id", 'proofRecordedAt', v_ship."proof_recorded_at", 'cancelledAt', v_ship."cancelled_at", 'archivedAt', v_ship."archived_at", 'createdBy', v_ship."created_by", 'createdAt', v_ship."created_at", 'updatedAt', v_ship."updated_at", 'packages', (select coalesce(jsonb_agg(jsonb_build_object('id', pk."id", 'position', pk."position", 'weightGrams', pk."weight_grams", 'lengthMm', pk."length_mm", 'widthMm', pk."width_mm", 'heightMm', pk."height_mm", 'reference', pk."reference") order by pk."position"), '[]'::jsonb) from "better_supabase"."shipment_packages" pk where pk."shipment_id" = v_ship."id"), 'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', sl."id", 'position', sl."position", 'direction', sl."direction",
    'variantId', sl."variant_id", 'locationId', sl."location_id", 'quantity', sl."quantity"::text, 'allocationId', sl."allocation_id",
    'detail', sl."detail", 'disposition', sl."disposition", 'movementId', sl."movement_id", 'movedAt', sl."moved_at")
    order by sl."position"), '[]'::jsonb) from "better_supabase"."shipment_lines" sl where sl."shipment_id" = v_ship."id")));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_transfer_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event('transfer.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'transfer', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>in_transit' then 'ship' when 'in_transit>received' then 'receive' when 'draft>cancelled' then 'cancel' when 'in_transit>cancelled' then 'cancel' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'stock-transfers/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/inventory');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'transfer', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_work_order_status()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'work_order', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.run_rules (
  tenant       uuid,
  subject_type text,
  trigger      text,
  subject_id   text,
  subject      jsonb,
  time_zone    text  DEFAULT 'UTC'::text,
  old_subject  jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_fields jsonb;
  v_rule "better_supabase"."automations";
  v_result jsonb;
  v_from jsonb;
  v_matches jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs rules' using errcode = '42501', hint = 'AUTOMATION_FORBIDDEN';
  end if;
  perform "better_supabase"."install_default_rules"(run_rules.tenant);
  v_fields := "better_supabase"."rule_field_map"(run_rules.subject_type);
  for v_rule in
    select * from "better_supabase"."automations" x
    where x."tenant_id" = run_rules.tenant
      and (run_rules.subject_type is null or x."subject_type" = run_rules.subject_type)
      and x."trigger" in (run_rules.trigger, regexp_replace(run_rules.trigger, '(\.status_changed):.*$', '\1')) and x."enabled" and x."timing" is null
    order by x."rank" collate "C"
  loop
    if run_rules.subject_type is null then
      v_fields := "better_supabase"."rule_field_map"(v_rule."subject_type");
    end if;
    v_result := "better_supabase"."rule_evaluate"(v_rule."conditions", run_rules.subject, v_fields, coalesce(run_rules.time_zone, 'UTC'), now());
    v_from := "better_supabase"."rule_from_evaluate"(v_rule."from_conditions", run_rules.old_subject, v_fields, coalesce(run_rules.time_zone, 'UTC'), now());
    v_result := jsonb_build_object('matched', (v_result ->> 'matched')::boolean and (v_from ->> 'matched')::boolean, 'results', (v_result -> 'results') || (v_from -> 'results'));
    perform "better_supabase"."record_rule_evaluation"(v_rule."id", run_rules.subject_id, (v_result ->> 'matched')::boolean, v_result -> 'results', 'live');
    if (v_result ->> 'matched')::boolean then
      v_matches := v_matches || jsonb_build_array(jsonb_build_object('rule', jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'subjectType', v_rule."subject_type", 'trigger', v_rule."trigger", 'name', v_rule."name", 'description', v_rule."description", 'conditions', v_rule."conditions", 'actions', v_rule."actions", 'enabled', v_rule."enabled", 'stopProcessing', v_rule."stop_processing", 'rank', v_rule."rank", 'version', v_rule."version", 'createdBy', v_rule."created_by", 'updatedBy', v_rule."updated_by", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at", 'defaultKey', v_rule."default_key", 'fromConditions', v_rule."from_conditions", 'timing', v_rule."timing", 'activatedAt', v_rule."activated_at"), 'results', v_result -> 'results'));
      exit when v_rule."stop_processing";
    end if;
  end loop;
  return v_matches;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_contract_obligation_status (
  obligation_id uuid,
  status        text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."contract_obligations"%rowtype;
  v_from text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."contract_obligations" x where x."id" = set_contract_obligation_status.obligation_id for update;
  if not found then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(v_row."owner_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.read'), false))) then
    raise exception 'obligation not found' using errcode = 'P0002', hint = 'CONTRACT_OBLIGATION_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'contracts.write'), false)) or coalesce(v_row."owner_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this obligation' using errcode = '42501', hint = 'CONTRACT_FORBIDDEN';
  end if;
  if set_contract_obligation_status.status is null or set_contract_obligation_status.status not in ('open', 'done', 'waived') then
    raise exception 'status must be open, done or waived' using errcode = '22023', hint = 'CONTRACT_INVALID';
  end if;
  v_from := v_row."status"::text;
  update "better_supabase"."contract_obligations" x set "status" = set_contract_obligation_status.status,
    "completed_at" = case when set_contract_obligation_status.status = 'open' then null else now() end,
    "completed_by" = case when set_contract_obligation_status.status = 'open' then null else auth.uid() end,
    "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('contract_obligation.status_changed', jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status", 'from', v_from, 'to', set_contract_obligation_status.status, 'transition', (case v_from || '>' || set_contract_obligation_status.status when 'open>done' then 'complete' when 'waived>done' then 'complete' when 'open>waived' then 'waive' when 'done>waived' then 'waive' when 'done>open' then 'reopen' when 'waived>open' then 'reopen' end)), 'obligations/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/contracts');
  perform better_supabase.audit_event(
    event_type => 'contract_obligation.status_changed',
    category => 'data',
    target_type => 'obligation',
    record_id => v_row."id"::text,
    summary => 'marked obligation' || ' ' || v_row."title",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'obligationId', v_row."id", 'contractId', v_row."contract_id", 'status', v_row."status", 'from', v_from, 'to', set_contract_obligation_status.status, 'transition', (case v_from || '>' || set_contract_obligation_status.status when 'open>done' then 'complete' when 'waived>done' then 'complete' when 'open>waived' then 'waive' when 'done>waived' then 'waive' when 'done>open' then 'reopen' when 'waived>open' then 'reopen' end))
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'contractId', v_row."contract_id", 'title', v_row."title", 'description', v_row."description", 'dueOn', v_row."due_on", 'ownerId', v_row."owner_id", 'status', v_row."status", 'overdue', (v_row."status" = 'open' and v_row."due_on" < current_date), 'completedAt', v_row."completed_at", 'completedBy', v_row."completed_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_dispatch_booking_status (
  booking_id           uuid,
  status               text,
  note                 text    DEFAULT NULL::text,
  completes_work_order boolean DEFAULT false,
  substatus            text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_order "better_supabase"."work_orders"%rowtype;
  v_focal "better_supabase"."dispatch_bookings"%rowtype;
  v_open bigint;
  v_completed bigint;
  v_on_site bigint;
  v_en_route bigint;
  v_flag boolean;
  v_status text;
  v_from text;
  v_row "better_supabase"."dispatch_bookings"%rowtype;
  v_from_booking text;
  v_to text := set_dispatch_booking_status.status;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select o.* into v_order from "better_supabase"."work_orders" o
  join "better_supabase"."dispatch_bookings" y on y."work_order_id" = o."id"
  where y."id" = set_dispatch_booking_status.booking_id
  for update of o;
  select * into v_row from "better_supabase"."dispatch_bookings" y where y."id" = set_dispatch_booking_status.booking_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'dispatch.manage'), false)) or (coalesce(v_row."technician_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'dispatch.work'), false))) then
    raise exception 'booking not found' using errcode = 'P0002', hint = 'DISPATCH_NOT_FOUND';
  end if;
  if v_order."status" = 'cancelled' then
    raise exception 'a cancelled work order takes no booking changes' using errcode = '55000', hint = 'DISPATCH_STATUS_INVALID';
  end if;
  if exists (select 1 from "better_supabase"."work_order_postings" po where po."work_order_id" = v_row."work_order_id") then
    raise exception 'the work order is posted and can''t change' using errcode = '55000', hint = 'DISPATCH_POSTED';
  end if;
  v_from_booking := v_row."status";
  if v_to = v_from_booking then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'status', v_row."status", 'substatus', v_row."substatus", 'completesWorkOrder', v_row."completes_work_order", 'enRouteAt', v_row."en_route_at", 'arrivedAt', v_row."arrived_at", 'completedAt', v_row."completed_at", 'cancelledAt', v_row."cancelled_at", 'note', v_row."note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if not (
    (v_to = 'en_route' and v_from_booking = 'scheduled')
    or (v_to = 'on_site' and v_from_booking in ('scheduled', 'en_route'))
    or (v_to = 'completed' and v_from_booking = 'on_site')
    or (v_to = 'cancelled' and v_from_booking in ('scheduled', 'en_route', 'on_site'))
  ) then
    raise exception 'a booking can''t move to that status from where it is' using errcode = '55000', hint = 'DISPATCH_TRANSITION_INVALID';
  end if;
  if v_to = 'cancelled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'dispatch.manage'), false)) then
    raise exception 'only a dispatcher can cancel a booking' using errcode = '42501', hint = 'DISPATCH_FORBIDDEN';
  end if;
  if coalesce(set_dispatch_booking_status.completes_work_order, false) and v_to <> 'completed' then
    raise exception 'only a completed booking can complete the work order' using errcode = '22023', hint = 'DISPATCH_BOOKING_INVALID';
  end if;
  update "better_supabase"."dispatch_bookings" y set
    "status" = v_to,
    "en_route_at" = case when v_to = 'en_route' then now() else y."en_route_at" end,
    "arrived_at" = case when v_to = 'on_site' then now() else y."arrived_at" end,
    "completed_at" = case when v_to = 'completed' then now() else y."completed_at" end,
    "cancelled_at" = case when v_to = 'cancelled' then now() else y."cancelled_at" end,
    "completes_work_order" = (v_to = 'completed' and coalesce(set_dispatch_booking_status.completes_work_order, false)),
    "substatus" = coalesce(nullif(btrim(set_dispatch_booking_status.substatus), ''), y."substatus"),
    "note" = coalesce(set_dispatch_booking_status.note, y."note"),
    "updated_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  if v_row."completes_work_order" then
    update "better_supabase"."dispatch_bookings" y set "status" = 'cancelled', "cancelled_at" = now(), "updated_at" = now()
    where y."work_order_id" = v_row."work_order_id" and y."id" <> v_row."id"
      and y."status" in ('scheduled', 'en_route', 'on_site');
  end if;
  perform "better_supabase".emit_event('dispatch_booking.status_changed', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'from', v_from_booking, 'to', v_row."status", 'transition', (case v_from_booking || '>' || v_row."status" when 'scheduled>en_route' then 'depart' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'on_site>completed' then 'complete' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'completesWorkOrder', v_row."completes_work_order"), 'work-orders/' || v_row."work_order_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/dispatch');
  perform better_supabase.audit_event(
    event_type => 'dispatch_booking.status_changed',
    category => 'data',
    target_type => 'dispatch_booking',
    record_id => v_row."id"::text,
    summary => 'booking ' || replace(v_row."status", '_', ' '),
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'from', v_from_booking, 'to', v_row."status", 'transition', (case v_from_booking || '>' || v_row."status" when 'scheduled>en_route' then 'depart' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'on_site>completed' then 'complete' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'completesWorkOrder', v_row."completes_work_order")
  );
  select
    count(*) filter (where y."status" in ('scheduled', 'en_route', 'on_site')),
    count(*) filter (where y."status" = 'completed'),
    count(*) filter (where y."status" = 'on_site'),
    count(*) filter (where y."status" = 'en_route'),
    coalesce(bool_or(y."completes_work_order"), false)
  into v_open, v_completed, v_on_site, v_en_route, v_flag
  from "better_supabase"."dispatch_bookings" y where y."work_order_id" = v_order."id";
  v_status := case
    when v_flag or (v_open = 0 and v_completed > 0) then 'done'
    when v_open = 0 then 'unscheduled'
    when v_on_site > 0 then 'on_site'
    when v_en_route > 0 then 'en_route'
    else 'scheduled'
  end;
  select * into v_focal from "better_supabase"."dispatch_bookings" y
  where y."work_order_id" = v_order."id" and y."status" <> 'cancelled'
  order by
    case y."status" when 'on_site' then 0 when 'en_route' then 1 when 'scheduled' then 2 else 3 end,
    case when y."status" = 'completed' then null else y."starts_at" end nulls last,
    y."ends_at" desc, y."id"
  limit 1;
  v_from := v_order."status";
  update "better_supabase"."work_orders" x set
    "status" = v_status,
    "technician_id" = v_focal."technician_id",
    "starts_at" = v_focal."starts_at",
    "ends_at" = v_focal."ends_at",
    "en_route_at" = case when v_status = 'en_route' and x."en_route_at" is null then now() else x."en_route_at" end,
    "arrived_at" = case when v_status = 'on_site' and x."arrived_at" is null then now() else x."arrived_at" end,
    "completed_at" = case when v_status = 'done' and x."completed_at" is null then now() else x."completed_at" end,
    "updated_at" = now()
  where x."id" = v_order."id"
  returning * into v_order;
  if v_from is distinct from v_status then
    perform "better_supabase".emit_event('work_order.status_changed', jsonb_build_object('organizationId', v_order."tenant_id"::text, 'id', v_order."id", 'from', v_from, 'to', v_status, 'transition', (case v_from || '>' || v_status when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'technicianId', v_order."technician_id", 'startsAt', v_order."starts_at"), 'work-orders/' || v_order."id"::text, (v_order."tenant_id")::text, null, 'better-supabase/dispatch');
  perform better_supabase.audit_event(
    event_type => 'work_order.status_changed',
    category => 'data',
    target_type => 'work_order',
    record_id => v_order."id"::text,
    target_label => v_order."title",
    summary => 'work order ' || replace(v_status, '_', ' '),
    tenant => (v_order."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_order."tenant_id"::text, 'id', v_order."id", 'from', v_from, 'to', v_status, 'transition', (case v_from || '>' || v_status when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'technicianId', v_order."technician_id", 'startsAt', v_order."starts_at")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'workOrderId', v_row."work_order_id", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'status', v_row."status", 'substatus', v_row."substatus", 'completesWorkOrder', v_row."completes_work_order", 'enRouteAt', v_row."en_route_at", 'arrivedAt', v_row."arrived_at", 'completedAt', v_row."completed_at", 'cancelledAt', v_row."cancelled_at", 'note', v_row."note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_shipment_label (
  shipment_id     uuid,
  carrier         text,
  service         text,
  tracking_number text,
  label_id        text,
  label_cost      bigint,
  currency        text,
  label_format    text   DEFAULT 'pdf'::text,
  label_url       text   DEFAULT NULL::text,
  tracking_url    text   DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_ship "better_supabase"."shipments"%rowtype;
  v_count integer;
  v_status text;
  v_at timestamptz;
  v_from text;
  v_line record;
  v_part record;
  v_movement uuid;
  v_claims text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_ship from "better_supabase"."shipments" x where x."id" = set_shipment_label.shipment_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_ship."tenant_id", 'shipments.manage'), false)) then
    raise exception 'shipment not found' using errcode = 'P0002', hint = 'SHIPMENT_NOT_FOUND';
  end if;
  if v_ship."status" <> 'draft' then
    raise exception 'only a draft shipment gets a label' using errcode = '55000', hint = 'SHIPMENT_NOT_DRAFT';
  end if;
  begin
    update "better_supabase"."shipments" x set
      "carrier" = set_shipment_label.carrier,
      "service" = set_shipment_label.service,
      "tracking_number" = set_shipment_label.tracking_number,
      "tracking_url" = set_shipment_label.tracking_url,
      "label_id" = set_shipment_label.label_id,
      "label_url" = set_shipment_label.label_url,
      "label_format" = coalesce(set_shipment_label.label_format, 'pdf'),
      "label_cost" = set_shipment_label.label_cost,
      "currency" = set_shipment_label.currency,
      "labeled_at" = now(),
      "updated_at" = now()
    where x."id" = v_ship."id"
    returning * into v_ship;
  exception
    when unique_violation then
      raise exception 'another shipment has this carrier and tracking number' using errcode = '23505', hint = 'SHIPMENT_TRACKING_TAKEN';
    when check_violation or not_null_violation then
      raise exception 'a label needs a carrier, service, tracking number, label id, a cost of zero or more and a currency' using errcode = '22023', hint = 'SHIPMENT_LABEL_INVALID';
  end;
  if v_ship."carrier" is null or v_ship."service" is null or v_ship."tracking_number" is null or v_ship."label_id" is null or v_ship."label_cost" is null then
    raise exception 'a label needs a carrier, service, tracking number, label id, a cost of zero or more and a currency' using errcode = '22023', hint = 'SHIPMENT_LABEL_INVALID';
  end if;
  if not better_supabase.import_run() is not null then
  for v_line in
    select x."id" as id, x."variant_id" as variant, x."location_id" as location, x."quantity" as quantity,
      x."detail" as detail, x."allocation_id" as allocation
    from "better_supabase"."shipment_lines" x
    where x."shipment_id" = v_ship."id" and x."direction" = 'outbound' and x."movement_id" is null
    order by x."position"
  loop
    if v_line.allocation is not null then
      v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  v_movement := ("better_supabase"."fulfill_allocation"(v_line.allocation, v_line.quantity, v_line.detail) ->> 'movementId')::uuid;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    else
      v_movement := "better_supabase"."move_stock"(v_ship."tenant_id", v_line.variant, v_line.location, -v_line.quantity, 'sale', 'shipment', v_ship."id"::text, null, v_line.detail);
    end if;
    update "better_supabase"."shipment_lines" x set "movement_id" = v_movement, "moved_at" = now(),
      "detail" = jsonb_strip_nulls(coalesce(v_line.detail, '{}'::jsonb) || jsonb_build_object('parts', (select jsonb_agg(jsonb_build_object('lotId', g.lot, 'quantity', g.quantity::text))
    from (select a."metadata" ->> 'lotId' as lot, (sum(-e."amount" / power(10::numeric, a."scale")))::numeric(20, 6) as quantity
      from "better_supabase"."ledger_entries" e join "better_supabase"."ledger_accounts" a on a."id" = e."account_id"
      where e."transaction_id" = v_movement and a."kind" = 'stock'
      group by a."metadata" ->> 'lotId') g)))
    where x."id" = v_line.id;
  end loop;
  end if;
  insert into "better_supabase"."shipment_tracking_events" ("tenant_id", "shipment_id", "external_id", "status", "occurred_at", "description", "source")
  values (v_ship."tenant_id", v_ship."id", 'label:' || v_ship."label_id", 'label_created', now(), 'Label created', 'carrier')
  on conflict ("shipment_id", "external_id") do nothing;
  perform "better_supabase".emit_event('shipment.labeled', jsonb_build_object('organizationId', v_ship."tenant_id"::text, 'id', v_ship."id", 'carrier', v_ship."carrier", 'service', v_ship."service", 'trackingNumber', v_ship."tracking_number"), 'shipments/' || v_ship."id"::text, (v_ship."tenant_id")::text, null, 'better-supabase/shipments');
  perform better_supabase.audit_event(
    event_type => 'shipment.labeled',
    category => 'data',
    target_type => 'shipment',
    record_id => v_ship."id"::text,
    target_label => v_ship."reference",
    summary => 'bought shipping label',
    tenant => (v_ship."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_ship."tenant_id"::text, 'id', v_ship."id", 'carrier', v_ship."carrier", 'service', v_ship."service", 'trackingNumber', v_ship."tracking_number")
  );
  select t."status", t."occurred_at" into v_status, v_at
    from "better_supabase"."shipment_tracking_events" t
    where t."shipment_id" = v_ship."id"
    order by t."occurred_at" desc, array_position(array['label_created', 'in_transit', 'out_for_delivery', 'delivered', 'exception', 'returned']::text[], t."status") desc
    limit 1;
  if v_status is not null and v_ship."status" <> 'cancelled' and v_status <> v_ship."status" then
    v_from := v_ship."status";
    update "better_supabase"."shipments" x set
      "status" = v_status,
      "delivered_at" = case when v_status = 'delivered' then v_at end,
      "updated_at" = now()
    where x."id" = v_ship."id"
    returning * into v_ship;
    perform "better_supabase".emit_event('shipment.status_changed', jsonb_build_object('organizationId', v_ship."tenant_id"::text, 'id', v_ship."id", 'from', v_from, 'to', v_ship."status", 'transition', (case v_from || '>' || v_ship."status"::text when 'draft>label_created' then 'label' when 'in_transit>label_created' then 'label' when 'out_for_delivery>label_created' then 'label' when 'delivered>label_created' then 'label' when 'exception>label_created' then 'label' when 'returned>label_created' then 'label' when 'draft>in_transit' then 'move' when 'label_created>in_transit' then 'move' when 'out_for_delivery>in_transit' then 'move' when 'delivered>in_transit' then 'move' when 'exception>in_transit' then 'move' when 'returned>in_transit' then 'move' when 'draft>out_for_delivery' then 'take_out' when 'label_created>out_for_delivery' then 'take_out' when 'in_transit>out_for_delivery' then 'take_out' when 'delivered>out_for_delivery' then 'take_out' when 'exception>out_for_delivery' then 'take_out' when 'returned>out_for_delivery' then 'take_out' when 'draft>delivered' then 'deliver' when 'label_created>delivered' then 'deliver' when 'in_transit>delivered' then 'deliver' when 'out_for_delivery>delivered' then 'deliver' when 'exception>delivered' then 'deliver' when 'returned>delivered' then 'deliver' when 'draft>exception' then 'hold_up' when 'label_created>exception' then 'hold_up' when 'in_transit>exception' then 'hold_up' when 'out_for_delivery>exception' then 'hold_up' when 'delivered>exception' then 'hold_up' when 'returned>exception' then 'hold_up' when 'draft>returned' then 'return' when 'label_created>returned' then 'return' when 'in_transit>returned' then 'return' when 'out_for_delivery>returned' then 'return' when 'delivered>returned' then 'return' when 'exception>returned' then 'return' when 'draft>cancelled' then 'cancel' when 'label_created>cancelled' then 'cancel' end), 'trackingNumber', v_ship."tracking_number"), 'shipments/' || v_ship."id"::text, (v_ship."tenant_id")::text, null, 'better-supabase/shipments');
  end if;
  return jsonb_build_object('id', v_ship."id", 'organizationId', v_ship."tenant_id"::text, 'reference', v_ship."reference", 'status', v_ship."status", 'from', v_ship."from_address", 'to', v_ship."to_address", 'direction', v_ship."direction", 'fromLocationId', v_ship."from_location_id", 'subjectType', v_ship."subject_type", 'subjectId', v_ship."subject_id", 'carrier', v_ship."carrier", 'service', v_ship."service", 'trackingNumber', v_ship."tracking_number", 'trackingUrl', v_ship."tracking_url", 'labelId', v_ship."label_id", 'labelUrl', v_ship."label_url", 'labelFormat', v_ship."label_format", 'labelCost', v_ship."label_cost"::text, 'currency', v_ship."currency", 'labeledAt', v_ship."labeled_at", 'deliveredAt', v_ship."delivered_at", 'deliveredTo', v_ship."delivered_to", 'proofReference', v_ship."proof_reference", 'proofAttachmentId', v_ship."proof_attachment_id", 'proofRecordedAt', v_ship."proof_recorded_at", 'cancelledAt', v_ship."cancelled_at", 'archivedAt', v_ship."archived_at", 'createdBy', v_ship."created_by", 'createdAt', v_ship."created_at", 'updatedAt', v_ship."updated_at", 'packages', (select coalesce(jsonb_agg(jsonb_build_object('id', pk."id", 'position', pk."position", 'weightGrams', pk."weight_grams", 'lengthMm', pk."length_mm", 'widthMm', pk."width_mm", 'heightMm', pk."height_mm", 'reference', pk."reference") order by pk."position"), '[]'::jsonb) from "better_supabase"."shipment_packages" pk where pk."shipment_id" = v_ship."id"), 'lines', (select coalesce(jsonb_agg(jsonb_build_object('id', sl."id", 'position', sl."position", 'direction', sl."direction",
    'variantId', sl."variant_id", 'locationId', sl."location_id", 'quantity', sl."quantity"::text, 'allocationId', sl."allocation_id",
    'detail', sl."detail", 'disposition', sl."disposition", 'movementId', sl."movement_id", 'movedAt', sl."moved_at")
    order by sl."position"), '[]'::jsonb) from "better_supabase"."shipment_lines" sl where sl."shipment_id" = v_ship."id"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_work_order_status (
  work_order_id uuid,
  status        text,
  note          text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."work_orders"%rowtype;
  v_from text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."work_orders" x where x."id" = set_work_order_status.work_order_id for update;
  if not found or not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'dispatch.manage'), false)) or (coalesce(v_row."technician_id" = auth.uid(), false) and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'dispatch.work'), false))) then
    raise exception 'work order not found' using errcode = 'P0002', hint = 'DISPATCH_NOT_FOUND';
  end if;
  v_from := v_row."status";
  if set_work_order_status.status = v_from then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'title', v_row."title", 'description', v_row."description", 'priority', v_row."priority", 'status', v_row."status", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'day', (v_row."starts_at" at time zone 'UTC')::date, 'locationId', v_row."location_id", 'assetId', v_row."asset_id", 'bookingId', v_row."booking_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'address', v_row."address", 'enRouteAt', v_row."en_route_at", 'arrivedAt', v_row."arrived_at", 'completedAt', v_row."completed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason", 'completionNote', v_row."completion_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
  end if;
  if not (
    (set_work_order_status.status = 'en_route' and v_from = 'scheduled')
    or (set_work_order_status.status = 'on_site' and v_from in ('scheduled', 'en_route'))
    or (set_work_order_status.status = 'done' and v_from = 'on_site')
    or (set_work_order_status.status = 'cancelled' and v_from in ('unscheduled', 'scheduled', 'en_route', 'on_site'))
  ) then
    raise exception 'a work order can''t move to that status from where it is' using errcode = '55000', hint = 'DISPATCH_TRANSITION_INVALID';
  end if;
  if set_work_order_status.status = 'cancelled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'dispatch.manage'), false)) then
    raise exception 'only a dispatcher can cancel a work order' using errcode = '42501', hint = 'DISPATCH_FORBIDDEN';
  end if;
  update "better_supabase"."work_orders" x set
    "status" = set_work_order_status.status,
    "en_route_at" = case when set_work_order_status.status = 'en_route' then now() else x."en_route_at" end,
    "arrived_at" = case when set_work_order_status.status = 'on_site' then now() else x."arrived_at" end,
    "completed_at" = case when set_work_order_status.status = 'done' then now() else x."completed_at" end,
    "completion_note" = case when set_work_order_status.status = 'done' then set_work_order_status.note else x."completion_note" end,
    "cancelled_at" = case when set_work_order_status.status = 'cancelled' then now() else x."cancelled_at" end,
    "cancel_reason" = case when set_work_order_status.status = 'cancelled' then set_work_order_status.note else x."cancel_reason" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('work_order.status_changed', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'from', v_from, 'to', v_row."status", 'transition', (case v_from || '>' || set_work_order_status.status when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at"), 'work-orders/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/dispatch');
  perform better_supabase.audit_event(
    event_type => 'work_order.status_changed',
    category => 'data',
    target_type => 'work_order',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'work order ' || replace(v_row."status", '_', ' '),
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'id', v_row."id", 'from', v_from, 'to', v_row."status", 'transition', (case v_from || '>' || set_work_order_status.status when 'scheduled>unscheduled' then 'unschedule' when 'en_route>unscheduled' then 'unschedule' when 'on_site>unscheduled' then 'unschedule' when 'done>unscheduled' then 'unschedule' when 'unscheduled>scheduled' then 'schedule' when 'en_route>scheduled' then 'schedule' when 'on_site>scheduled' then 'schedule' when 'done>scheduled' then 'schedule' when 'unscheduled>en_route' then 'depart' when 'scheduled>en_route' then 'depart' when 'on_site>en_route' then 'depart' when 'done>en_route' then 'depart' when 'unscheduled>on_site' then 'arrive' when 'scheduled>on_site' then 'arrive' when 'en_route>on_site' then 'arrive' when 'done>on_site' then 'arrive' when 'unscheduled>done' then 'complete' when 'scheduled>done' then 'complete' when 'en_route>done' then 'complete' when 'on_site>done' then 'complete' when 'unscheduled>cancelled' then 'cancel' when 'scheduled>cancelled' then 'cancel' when 'en_route>cancelled' then 'cancel' when 'on_site>cancelled' then 'cancel' end), 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id"::text, 'title', v_row."title", 'description', v_row."description", 'priority', v_row."priority", 'status', v_row."status", 'technicianId', v_row."technician_id", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'day', (v_row."starts_at" at time zone 'UTC')::date, 'locationId', v_row."location_id", 'assetId', v_row."asset_id", 'bookingId', v_row."booking_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'address', v_row."address", 'enRouteAt', v_row."en_route_at", 'arrivedAt', v_row."arrived_at", 'completedAt', v_row."completed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason", 'completionNote', v_row."completion_note", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.sources_ready_to_invoice (
  tenant uuid,
  party  jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', sources_ready_to_invoice.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('type', g."sourceType", 'id', g."sourceId", 'reference', g.ref, 'currency', g.currency,
      'lines', g.lines, 'quantity', g.quantity::text, 'amount', g.amount::text) order by g."sourceType", g.ref, g."sourceId")
    from (select c."sourceType", c."sourceId", min(c.ref) as ref, min(c.currency) as currency, count(*) as lines, sum(c.qty) as quantity,
        sum(round(c.qty * c."unitAmount") - c."discountAmount")::bigint as amount
      from (
  select r.source_type as "sourceType", r.source_id as "sourceId", r.source_line as "sourceLine", r.order_line as "orderLine",
    r.ref, r.pos, r.title || ' (' || r.ref || ')' as description, q.qty, r.avail, r.requested,
    r.unit_amount as "unitAmount",
    (round(r.discount::numeric * (r.done + r.earlier + q.qty) / r.order_quantity) - round(r.discount::numeric * (r.done + r.earlier) / r.order_quantity))::bigint as "discountAmount",
    case when n.net > 0 then round(r.tax * 10000.0 / n.net)::integer else 0 end as "taxRateBps",
    r.tax_code_id as "taxCodeId", r.variant, r.billing_party as "billingParty", r.billing_party_id as "billingPartyId",
    r.billing_account_id as "billingAccountId", r.unit_cost as "unitCost", r.currency, r.tax_inclusive as "taxInclusive", r.buyer
  from (select x.*, 0::numeric as earlier from (
    select 'order'::text as source_type, o."id" as source_id, l."id" as source_line, l."id" as order_line,
      o."number"::text as ref, l."position" as pos, l."title" as title,
      greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end - l."quantity_returned", 0)::numeric - d.done as avail,
      want.qty as requested, d.done, l."quantity"::numeric as order_quantity, l."unit_amount" as unit_amount,
      l."discount" as discount, l."total" as total, l."tax" as tax, o."tax_inclusive" as tax_inclusive,
      l."tax_code_id" as tax_code_id, l."variant_id" as variant,
      l."billing_party" as billing_party,
      l."billing_party_id" as billing_party_id,
      l."billing_account_id" as billing_account_id,
      l."unit_cost" as unit_cost,
      o."currency"::text as currency, o."buyer" as buyer,
      greatest(least(l."quantity", greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end, coalesce((select sum(dl."quantity") from "better_supabase"."shipments" ds
        join "better_supabase"."shipment_lines" dl on dl."shipment_id" = ds."id" and dl."direction" = 'outbound'
        where ds."tenant_id" = o."tenant_id" and ds."subject_type" = 'order' and ds."subject_id" = o."id"::text
          and ds."status" = 'delivered' and dl."variant_id" = l."variant_id"), 0))) - l."quantity_returned", 0)::numeric - d.done as line_open
    from "better_supabase"."orders" o
    join "better_supabase"."order_lines" l on l."order_id" = o."id"
    left join lateral (select null::numeric as qty) want on true
    cross join lateral (select coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
      where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done) d
    where o."tenant_id" = sources_ready_to_invoice.tenant and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected"
      and (sources_ready_to_invoice.party is null or (o."buyer" @> sources_ready_to_invoice.party))
    union all
    select 'shipment'::text, sh."id", sl."id", l."id",
      coalesce(sh."reference", sh."id"::text), l."position", l."title",
      least(sl."quantity"::numeric - coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
        where z."source" = 'shipment' and z."source_line_id" = sl."id" and zi."status" <> 'void'), 0),
        greatest(least(l."quantity", greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end, coalesce((select sum(dl."quantity") from "better_supabase"."shipments" ds
        join "better_supabase"."shipment_lines" dl on dl."shipment_id" = ds."id" and dl."direction" = 'outbound'
        where ds."tenant_id" = o."tenant_id" and ds."subject_type" = 'order' and ds."subject_id" = o."id"::text
          and ds."status" = 'delivered' and dl."variant_id" = l."variant_id"), 0))) - l."quantity_returned", 0)::numeric - d.done),
      null::numeric, d.done, l."quantity"::numeric, l."unit_amount",
      l."discount", l."total", l."tax", o."tax_inclusive",
      l."tax_code_id", l."variant_id",
      l."billing_party",
      l."billing_party_id",
      l."billing_account_id",
      l."unit_cost",
      o."currency"::text, o."buyer",
      greatest(least(l."quantity", greatest(case when l."requires_shipping" then l."quantity_fulfilled" else l."quantity" end, coalesce((select sum(dl."quantity") from "better_supabase"."shipments" ds
        join "better_supabase"."shipment_lines" dl on dl."shipment_id" = ds."id" and dl."direction" = 'outbound'
        where ds."tenant_id" = o."tenant_id" and ds."subject_type" = 'order' and ds."subject_id" = o."id"::text
          and ds."status" = 'delivered' and dl."variant_id" = l."variant_id"), 0))) - l."quantity_returned", 0)::numeric - d.done
    from "better_supabase"."shipments" sh
    join "better_supabase"."shipment_lines" sl on sl."shipment_id" = sh."id" and sl."direction" = 'outbound'
    join "better_supabase"."orders" o on o."id"::text = sh."subject_id" and o."tenant_id" = sh."tenant_id" and o."status" in ('confirmed', 'paid', 'fulfilled', 'completed') and o."invoiced_at" is null and o."is_selected"
    join lateral (select x.* from "better_supabase"."order_lines" x where x."order_id" = o."id" and x."variant_id" = sl."variant_id"
      order by x."position", x."id" limit 1) l on true
    left join lateral (select null::numeric as qty) want on true
    cross join lateral (select coalesce((select sum(z."quantity") from "better_supabase"."invoice_line_sources" z join "better_supabase"."invoices" zi on zi."id" = z."invoice_id"
      where z."order_line_id" = l."id" and zi."status" <> 'void'), 0)::numeric as done) d
    where sh."tenant_id" = sources_ready_to_invoice.tenant and sh."subject_type" = 'order'
      and sh."status" = 'delivered'
      and (sources_ready_to_invoice.party is null or (o."buyer" @> sources_ready_to_invoice.party))) x) r
  cross join lateral (select least(coalesce(r.requested, r.avail), r.avail, r.line_open - r.earlier) as qty) q
  cross join lateral (select case when r.tax_inclusive then r.total - r.tax else r.total end as net) n
  where q.qty > 0 or r.avail <= 0 or r.requested is not null) c where c.qty > 0
      group by c."sourceType", c."sourceId") g), '[]'::jsonb)
    || coalesce((select jsonb_agg(jsonb_build_object('type', 'time', 'id', null, 'reference', x.value ->> 'description', 'currency', x.value ->> 'currency',
        'lines', 1, 'quantity', x.value ->> 'quantity', 'amount', round((x.value ->> 'quantity')::numeric * (x.value ->> 'unitAmount')::numeric)::bigint::text,
        'entryIds', x.value -> 'entryIds') order by x.ordinality)
      from jsonb_array_elements("better_supabase"."time_lines_for_invoice"(sources_ready_to_invoice.tenant, case when sources_ready_to_invoice.party is null then null else jsonb_build_object('subject', sources_ready_to_invoice.party) end, 'subject')) with ordinality x(value, ordinality)), '[]'::jsonb);
end;
$function$;

CREATE TRIGGER bsb_accounting_entry_status_guard
  AFTER UPDATE ON better_supabase.accounting_entries
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_accounting_entry_status();

CREATE TRIGGER bsb_accounting_entry_status_record
  AFTER UPDATE ON better_supabase.accounting_entries
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_accounting_entry_status();

CREATE TRIGGER bsb_application_state_guard
  AFTER UPDATE ON better_supabase.applications
  FOR EACH ROW
  WHEN ((old.state IS DISTINCT FROM new.state))
  EXECUTE FUNCTION better_supabase.guard_application_state();

CREATE TRIGGER bsb_application_state_insert_guard
  AFTER INSERT ON better_supabase.applications
  FOR EACH ROW
  WHEN ((new.state = ANY (ARRAY['hired'::text, 'rejected'::text, 'withdrawn'::text])))
  EXECUTE FUNCTION better_supabase.guard_application_state();

CREATE TRIGGER bsb_application_state_record
  AFTER UPDATE ON better_supabase.applications
  FOR EACH ROW
  WHEN ((old.state IS DISTINCT FROM new.state))
  EXECUTE FUNCTION better_supabase.record_application_state();

CREATE TRIGGER bsb_bank_transaction_status_guard
  AFTER UPDATE ON better_supabase.bank_transactions
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_bank_transaction_status();

CREATE TRIGGER bsb_bank_transaction_status_record
  AFTER UPDATE ON better_supabase.bank_transactions
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_bank_transaction_status();

CREATE TRIGGER bsb_billing_charge_status_guard
  AFTER UPDATE ON better_supabase.billing_charges
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_billing_charge_status();

CREATE TRIGGER bsb_billing_charge_status_record
  AFTER UPDATE ON better_supabase.billing_charges
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_billing_charge_status();

CREATE TRIGGER bsb_cart_status_guard
  AFTER UPDATE ON better_supabase.carts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_cart_status();

CREATE TRIGGER bsb_cart_status_record
  AFTER UPDATE ON better_supabase.carts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_cart_status();

CREATE TRIGGER bsb_contract_obligation_status_guard
  AFTER UPDATE ON better_supabase.contract_obligations
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_contract_obligation_status();

CREATE TRIGGER bsb_contract_obligation_status_record
  AFTER UPDATE ON better_supabase.contract_obligations
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_contract_obligation_status();

CREATE TRIGGER bsb_contract_status_guard
  AFTER UPDATE ON better_supabase.contracts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_contract_status();

CREATE TRIGGER bsb_contract_status_insert_guard
  AFTER INSERT ON better_supabase.contracts
  FOR EACH ROW
  WHEN ((new.status = 'active'::text))
  EXECUTE FUNCTION better_supabase.guard_contract_status();

CREATE TRIGGER bsb_contract_status_record
  AFTER UPDATE ON better_supabase.contracts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_contract_status();

CREATE TRIGGER bsb_dispatch_booking_status_guard
  AFTER UPDATE ON better_supabase.dispatch_bookings
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_dispatch_booking_status();

CREATE TRIGGER bsb_dispatch_booking_status_record
  AFTER UPDATE ON better_supabase.dispatch_bookings
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_dispatch_booking_status();

CREATE TRIGGER bsb_employee_status_guard
  AFTER UPDATE ON better_supabase.employees
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_employee_status();

CREATE TRIGGER bsb_employee_status_record
  AFTER UPDATE ON better_supabase.employees
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_employee_status();

CREATE TRIGGER bsb_hours_approval_status_guard
  AFTER UPDATE ON better_supabase.hours_approvals
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_hours_approval_status();

CREATE TRIGGER bsb_hours_approval_status_insert_guard
  AFTER INSERT ON better_supabase.hours_approvals
  FOR EACH ROW
  WHEN ((new.status = ANY (ARRAY['approved'::text, 'rejected'::text])))
  EXECUTE FUNCTION better_supabase.guard_hours_approval_status();

CREATE TRIGGER bsb_hours_approval_status_record
  AFTER UPDATE ON better_supabase.hours_approvals
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_hours_approval_status();

CREATE TRIGGER bsb_invoice_status_guard
  AFTER UPDATE ON better_supabase.invoices
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_invoice_status();

CREATE TRIGGER bsb_invoice_status_insert_guard
  AFTER INSERT ON better_supabase.invoices
  FOR EACH ROW
  WHEN ((new.status = ANY (ARRAY['void'::text, 'uncollectible'::text])))
  EXECUTE FUNCTION better_supabase.guard_invoice_status();

CREATE TRIGGER bsb_invoice_status_record
  AFTER UPDATE ON better_supabase.invoices
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_invoice_status();

CREATE TRIGGER bsb_job_opening_status_guard
  AFTER UPDATE ON better_supabase.job_openings
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_job_opening_status();

CREATE TRIGGER bsb_job_opening_status_record
  AFTER UPDATE ON better_supabase.job_openings
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_job_opening_status();

CREATE TRIGGER bsb_fulfillment_status_guard
  AFTER UPDATE ON better_supabase.order_fulfillments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_fulfillment_status();

CREATE TRIGGER bsb_fulfillment_status_record
  AFTER UPDATE ON better_supabase.order_fulfillments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_fulfillment_status();

CREATE TRIGGER bsb_order_payment_status_guard
  AFTER UPDATE ON better_supabase.order_payments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_order_payment_status();

CREATE TRIGGER bsb_order_payment_status_record
  AFTER UPDATE ON better_supabase.order_payments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_order_payment_status();

CREATE TRIGGER bsb_order_refund_status_guard
  AFTER UPDATE ON better_supabase.order_refunds
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_order_refund_status();

CREATE TRIGGER bsb_order_refund_status_record
  AFTER UPDATE ON better_supabase.order_refunds
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_order_refund_status();

CREATE TRIGGER bsb_return_status_guard
  AFTER UPDATE ON better_supabase.order_returns
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_return_status();

CREATE TRIGGER bsb_return_status_insert_guard
  AFTER INSERT ON better_supabase.order_returns
  FOR EACH ROW
  WHEN ((new.status = 'rejected'::text))
  EXECUTE FUNCTION better_supabase.guard_return_status();

CREATE TRIGGER bsb_return_status_record
  AFTER UPDATE ON better_supabase.order_returns
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_return_status();

CREATE TRIGGER bsb_order_status_guard
  AFTER UPDATE ON better_supabase.orders
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_order_status();

CREATE TRIGGER bsb_order_status_record
  AFTER UPDATE ON better_supabase.orders
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_order_status();

CREATE TRIGGER bsb_payment_batch_item_status_guard
  AFTER UPDATE ON better_supabase.payment_batch_items
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payment_batch_item_status();

CREATE TRIGGER bsb_payment_batch_item_status_record
  AFTER UPDATE ON better_supabase.payment_batch_items
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payment_batch_item_status();

CREATE TRIGGER bsb_payment_batch_status_guard
  AFTER UPDATE ON better_supabase.payment_batches
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payment_batch_status();

CREATE TRIGGER bsb_payment_batch_status_record
  AFTER UPDATE ON better_supabase.payment_batches
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payment_batch_status();

CREATE TRIGGER bsb_payment_dispute_status_guard
  AFTER UPDATE ON better_supabase.payment_disputes
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payment_dispute_status();

CREATE TRIGGER bsb_payment_dispute_status_record
  AFTER UPDATE ON better_supabase.payment_disputes
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payment_dispute_status();

CREATE TRIGGER bsb_payment_mandate_status_guard
  AFTER UPDATE ON better_supabase.payment_mandates
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payment_mandate_status();

CREATE TRIGGER bsb_payment_mandate_status_record
  AFTER UPDATE ON better_supabase.payment_mandates
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payment_mandate_status();

CREATE TRIGGER bsb_payment_refund_status_guard
  AFTER UPDATE ON better_supabase.payment_refunds
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payment_refund_status();

CREATE TRIGGER bsb_payment_refund_status_record
  AFTER UPDATE ON better_supabase.payment_refunds
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payment_refund_status();

CREATE TRIGGER bsb_payment_status_guard
  AFTER UPDATE ON better_supabase.payments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payment_status();

CREATE TRIGGER bsb_payment_status_record
  AFTER UPDATE ON better_supabase.payments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payment_status();

CREATE TRIGGER bsb_payroll_run_status_guard
  AFTER UPDATE ON better_supabase.payroll_runs
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_payroll_run_status();

CREATE TRIGGER bsb_payroll_run_status_record
  AFTER UPDATE ON better_supabase.payroll_runs
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_payroll_run_status();

CREATE TRIGGER bsb_purchase_order_status_guard
  AFTER UPDATE ON better_supabase.purchase_orders
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_purchase_order_status();

CREATE TRIGGER bsb_purchase_order_status_insert_guard
  AFTER INSERT ON better_supabase.purchase_orders
  FOR EACH ROW
  WHEN ((new.status = 'ordered'::text))
  EXECUTE FUNCTION better_supabase.guard_purchase_order_status();

CREATE TRIGGER bsb_purchase_order_status_record
  AFTER UPDATE ON better_supabase.purchase_orders
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_purchase_order_status();

CREATE TRIGGER bsb_purchase_requisition_status_guard
  AFTER UPDATE ON better_supabase.purchase_requisitions
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_purchase_requisition_status();

CREATE TRIGGER bsb_purchase_requisition_status_insert_guard
  AFTER INSERT ON better_supabase.purchase_requisitions
  FOR EACH ROW
  WHEN ((new.status = ANY (ARRAY['approved'::text, 'rejected'::text])))
  EXECUTE FUNCTION better_supabase.guard_purchase_requisition_status();

CREATE TRIGGER bsb_purchase_requisition_status_record
  AFTER UPDATE ON better_supabase.purchase_requisitions
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_purchase_requisition_status();

CREATE TRIGGER bsb_quote_status_guard
  AFTER UPDATE ON better_supabase.quotes
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_quote_status();

CREATE TRIGGER bsb_quote_status_insert_guard
  AFTER INSERT ON better_supabase.quotes
  FOR EACH ROW
  WHEN ((new.status = ANY (ARRAY['accepted'::text, 'rejected'::text, 'changes_requested'::text])))
  EXECUTE FUNCTION better_supabase.guard_quote_status();

CREATE TRIGGER bsb_quote_status_record
  AFTER UPDATE ON better_supabase.quotes
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_quote_status();

CREATE TRIGGER bsb_rfq_quote_status_guard
  AFTER UPDATE ON better_supabase.rfq_quotes
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_rfq_quote_status();

CREATE TRIGGER bsb_rfq_quote_status_insert_guard
  AFTER INSERT ON better_supabase.rfq_quotes
  FOR EACH ROW
  WHEN ((new.status = ANY (ARRAY['awarded'::text, 'rejected'::text])))
  EXECUTE FUNCTION better_supabase.guard_rfq_quote_status();

CREATE TRIGGER bsb_rfq_quote_status_record
  AFTER UPDATE ON better_supabase.rfq_quotes
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_rfq_quote_status();

CREATE TRIGGER bsb_rfq_supplier_status_guard
  AFTER UPDATE ON better_supabase.rfq_suppliers
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_rfq_supplier_status();

CREATE TRIGGER bsb_rfq_supplier_status_record
  AFTER UPDATE ON better_supabase.rfq_suppliers
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_rfq_supplier_status();

CREATE TRIGGER bsb_rfq_status_guard
  AFTER UPDATE ON better_supabase.rfqs
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_rfq_status();

CREATE TRIGGER bsb_rfq_status_insert_guard
  AFTER INSERT ON better_supabase.rfqs
  FOR EACH ROW
  WHEN ((new.status = 'awarded'::text))
  EXECUTE FUNCTION better_supabase.guard_rfq_status();

CREATE TRIGGER bsb_rfq_status_record
  AFTER UPDATE ON better_supabase.rfqs
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_rfq_status();

CREATE TRIGGER bsb_shift_assignment_status_guard
  AFTER UPDATE ON better_supabase.shift_assignments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_shift_assignment_status();

CREATE TRIGGER bsb_shift_assignment_status_record
  AFTER UPDATE ON better_supabase.shift_assignments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_shift_assignment_status();

CREATE TRIGGER bsb_shift_swap_status_guard
  AFTER UPDATE ON better_supabase.shift_swaps
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_shift_swap_status();

CREATE TRIGGER bsb_shift_swap_status_insert_guard
  AFTER INSERT ON better_supabase.shift_swaps
  FOR EACH ROW
  WHEN ((new.status = ANY (ARRAY['approved'::text, 'rejected'::text, 'canceled'::text])))
  EXECUTE FUNCTION better_supabase.guard_shift_swap_status();

CREATE TRIGGER bsb_shift_swap_status_record
  AFTER UPDATE ON better_supabase.shift_swaps
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_shift_swap_status();

CREATE TRIGGER bsb_shift_status_guard
  AFTER UPDATE ON better_supabase.shifts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_shift_status();

CREATE TRIGGER bsb_shift_status_record
  AFTER UPDATE ON better_supabase.shifts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_shift_status();

CREATE TRIGGER bsb_shipment_status_guard
  AFTER UPDATE ON better_supabase.shipments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_shipment_status();

CREATE TRIGGER bsb_shipment_status_record
  AFTER UPDATE ON better_supabase.shipments
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_shipment_status();

CREATE TRIGGER bsb_stock_count_status_guard
  AFTER UPDATE ON better_supabase.stock_counts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_stock_count_status();

CREATE TRIGGER bsb_stock_count_status_insert_guard
  AFTER INSERT ON better_supabase.stock_counts
  FOR EACH ROW
  WHEN ((new.status = 'posted'::text))
  EXECUTE FUNCTION better_supabase.guard_stock_count_status();

CREATE TRIGGER bsb_stock_count_status_record
  AFTER UPDATE ON better_supabase.stock_counts
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_stock_count_status();

CREATE TRIGGER bsb_transfer_status_guard
  AFTER UPDATE ON better_supabase.stock_transfers
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_transfer_status();

CREATE TRIGGER bsb_transfer_status_record
  AFTER UPDATE ON better_supabase.stock_transfers
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_transfer_status();

CREATE TRIGGER bsb_time_rule_run_status_guard
  AFTER UPDATE ON better_supabase.time_rule_runs
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_time_rule_run_status();

CREATE TRIGGER bsb_time_rule_run_status_record
  AFTER UPDATE ON better_supabase.time_rule_runs
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_time_rule_run_status();

CREATE TRIGGER bsb_work_order_status_guard
  AFTER UPDATE ON better_supabase.work_orders
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.guard_work_order_status();

CREATE TRIGGER bsb_work_order_status_record
  AFTER UPDATE ON better_supabase.work_orders
  FOR EACH ROW
  WHEN ((old.status IS DISTINCT FROM new.status))
  EXECUTE FUNCTION better_supabase.record_work_order_status();

CREATE POLICY "bsb_status_history_read" ON "better_supabase"."status_history"
  FOR SELECT
  TO "authenticated"
  USING (
CASE subject_type
    WHEN 'work_item'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.work_items s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'change_request'::text THEN (EXISTS ( SELECT 1
       FROM public.change_requests s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'drive_node'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.drive_nodes s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'warranty_claim'::text THEN better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"'::text, 'id'::text, subject_id)
    WHEN 'subscription'::text THEN better_supabase.bsb_record_visible('"better_supabase"."subscriptions"'::text, 'id'::text, subject_id)
    WHEN 'purchase_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_orders"'::text, 'id'::text, subject_id)
    WHEN 'purchase_requisition'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_requisitions"'::text, 'id'::text, subject_id)
    WHEN 'transfer'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_transfers"'::text, 'id'::text, subject_id)
    WHEN 'stock_count'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_counts"'::text, 'id'::text, subject_id)
    WHEN 'order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."orders"'::text, 'id'::text, subject_id)
    WHEN 'fulfillment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_fulfillments"'::text, 'id'::text, subject_id)
    WHEN 'order_payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_payments"'::text, 'id'::text, subject_id)
    WHEN 'order_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_refunds"'::text, 'id'::text, subject_id)
    WHEN 'return'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_returns"'::text, 'id'::text, subject_id)
    WHEN 'cart'::text THEN better_supabase.bsb_record_visible('"better_supabase"."carts"'::text, 'id'::text, subject_id)
    WHEN 'quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."quotes"'::text, 'id'::text, subject_id)
    WHEN 'invoice'::text THEN better_supabase.bsb_record_visible('"better_supabase"."invoices"'::text, 'id'::text, subject_id)
    WHEN 'application'::text THEN better_supabase.bsb_record_visible('"better_supabase"."applications"'::text, 'id'::text, subject_id)
    WHEN 'job_opening'::text THEN better_supabase.bsb_record_visible('"better_supabase"."job_openings"'::text, 'id'::text, subject_id)
    WHEN 'employee'::text THEN better_supabase.bsb_record_visible('"better_supabase"."employees"'::text, 'id'::text, subject_id)
    WHEN 'billing_charge'::text THEN better_supabase.bsb_record_visible('"better_supabase"."billing_charges"'::text, 'id'::text, subject_id)
    WHEN 'hours_approval'::text THEN better_supabase.bsb_record_visible('"better_supabase"."hours_approvals"'::text, 'id'::text, subject_id)
    WHEN 'work_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."work_orders"'::text, 'id'::text, subject_id)
    WHEN 'dispatch_booking'::text THEN better_supabase.bsb_record_visible('"better_supabase"."dispatch_bookings"'::text, 'id'::text, subject_id)
    WHEN 'shipment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shipments"'::text, 'id'::text, subject_id)
    WHEN 'contract'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contracts"'::text, 'id'::text, subject_id)
    WHEN 'contract_obligation'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contract_obligations"'::text, 'id'::text, subject_id)
    WHEN 'shift'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shifts"'::text, 'id'::text, subject_id)
    WHEN 'shift_assignment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_assignments"'::text, 'id'::text, subject_id)
    WHEN 'shift_swap'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_swaps"'::text, 'id'::text, subject_id)
    WHEN 'accounting_entry'::text THEN better_supabase.bsb_record_visible('"better_supabase"."accounting_entries"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batches"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch_item'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batch_items"'::text, 'id'::text, subject_id)
    WHEN 'bank_transaction'::text THEN better_supabase.bsb_record_visible('"better_supabase"."bank_transactions"'::text, 'id'::text, subject_id)
    WHEN 'payroll_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payroll_runs"'::text, 'id'::text, subject_id)
    WHEN 'rfq'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfqs"'::text, 'id'::text, subject_id)
    WHEN 'rfq_quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_quotes"'::text, 'id'::text, subject_id)
    WHEN 'rfq_supplier'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_suppliers"'::text, 'id'::text, subject_id)
    WHEN 'time_rule_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."time_rule_runs"'::text, 'id'::text, subject_id)
    WHEN 'payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payments"'::text, 'id'::text, subject_id)
    WHEN 'payment_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_refunds"'::text, 'id'::text, subject_id)
    WHEN 'payment_dispute'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_disputes"'::text, 'id'::text, subject_id)
    WHEN 'payment_mandate'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_mandates"'::text, 'id'::text, subject_id)
    ELSE false
END);

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."status_history"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR
CASE subject_type
    WHEN 'work_item'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.work_items s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'change_request'::text THEN (EXISTS ( SELECT 1
       FROM public.change_requests s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'drive_node'::text THEN (EXISTS ( SELECT 1
       FROM better_supabase.drive_nodes s
      WHERE (s.id = (status_history.subject_id)::uuid)))
    WHEN 'warranty_claim'::text THEN better_supabase.bsb_record_visible('"better_supabase"."warranty_claims"'::text, 'id'::text, subject_id)
    WHEN 'subscription'::text THEN better_supabase.bsb_record_visible('"better_supabase"."subscriptions"'::text, 'id'::text, subject_id)
    WHEN 'purchase_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_orders"'::text, 'id'::text, subject_id)
    WHEN 'purchase_requisition'::text THEN better_supabase.bsb_record_visible('"better_supabase"."purchase_requisitions"'::text, 'id'::text, subject_id)
    WHEN 'transfer'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_transfers"'::text, 'id'::text, subject_id)
    WHEN 'stock_count'::text THEN better_supabase.bsb_record_visible('"better_supabase"."stock_counts"'::text, 'id'::text, subject_id)
    WHEN 'order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."orders"'::text, 'id'::text, subject_id)
    WHEN 'fulfillment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_fulfillments"'::text, 'id'::text, subject_id)
    WHEN 'order_payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_payments"'::text, 'id'::text, subject_id)
    WHEN 'order_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_refunds"'::text, 'id'::text, subject_id)
    WHEN 'return'::text THEN better_supabase.bsb_record_visible('"better_supabase"."order_returns"'::text, 'id'::text, subject_id)
    WHEN 'cart'::text THEN better_supabase.bsb_record_visible('"better_supabase"."carts"'::text, 'id'::text, subject_id)
    WHEN 'quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."quotes"'::text, 'id'::text, subject_id)
    WHEN 'invoice'::text THEN better_supabase.bsb_record_visible('"better_supabase"."invoices"'::text, 'id'::text, subject_id)
    WHEN 'application'::text THEN better_supabase.bsb_record_visible('"better_supabase"."applications"'::text, 'id'::text, subject_id)
    WHEN 'job_opening'::text THEN better_supabase.bsb_record_visible('"better_supabase"."job_openings"'::text, 'id'::text, subject_id)
    WHEN 'employee'::text THEN better_supabase.bsb_record_visible('"better_supabase"."employees"'::text, 'id'::text, subject_id)
    WHEN 'billing_charge'::text THEN better_supabase.bsb_record_visible('"better_supabase"."billing_charges"'::text, 'id'::text, subject_id)
    WHEN 'hours_approval'::text THEN better_supabase.bsb_record_visible('"better_supabase"."hours_approvals"'::text, 'id'::text, subject_id)
    WHEN 'work_order'::text THEN better_supabase.bsb_record_visible('"better_supabase"."work_orders"'::text, 'id'::text, subject_id)
    WHEN 'dispatch_booking'::text THEN better_supabase.bsb_record_visible('"better_supabase"."dispatch_bookings"'::text, 'id'::text, subject_id)
    WHEN 'shipment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shipments"'::text, 'id'::text, subject_id)
    WHEN 'contract'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contracts"'::text, 'id'::text, subject_id)
    WHEN 'contract_obligation'::text THEN better_supabase.bsb_record_visible('"better_supabase"."contract_obligations"'::text, 'id'::text, subject_id)
    WHEN 'shift'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shifts"'::text, 'id'::text, subject_id)
    WHEN 'shift_assignment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_assignments"'::text, 'id'::text, subject_id)
    WHEN 'shift_swap'::text THEN better_supabase.bsb_record_visible('"better_supabase"."shift_swaps"'::text, 'id'::text, subject_id)
    WHEN 'accounting_entry'::text THEN better_supabase.bsb_record_visible('"better_supabase"."accounting_entries"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batches"'::text, 'id'::text, subject_id)
    WHEN 'payment_batch_item'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_batch_items"'::text, 'id'::text, subject_id)
    WHEN 'bank_transaction'::text THEN better_supabase.bsb_record_visible('"better_supabase"."bank_transactions"'::text, 'id'::text, subject_id)
    WHEN 'payroll_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payroll_runs"'::text, 'id'::text, subject_id)
    WHEN 'rfq'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfqs"'::text, 'id'::text, subject_id)
    WHEN 'rfq_quote'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_quotes"'::text, 'id'::text, subject_id)
    WHEN 'rfq_supplier'::text THEN better_supabase.bsb_record_visible('"better_supabase"."rfq_suppliers"'::text, 'id'::text, subject_id)
    WHEN 'time_rule_run'::text THEN better_supabase.bsb_record_visible('"better_supabase"."time_rule_runs"'::text, 'id'::text, subject_id)
    WHEN 'payment'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payments"'::text, 'id'::text, subject_id)
    WHEN 'payment_refund'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_refunds"'::text, 'id'::text, subject_id)
    WHEN 'payment_dispute'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_disputes"'::text, 'id'::text, subject_id)
    WHEN 'payment_mandate'::text THEN better_supabase.bsb_record_visible('"better_supabase"."payment_mandates"'::text, 'id'::text, subject_id)
    ELSE false
END));

REVOKE ALL ON FUNCTION "better_supabase"."guard_accounting_entry_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_application_state"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_bank_transaction_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_billing_charge_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_cart_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_contract_obligation_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_contract_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_dispatch_booking_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_employee_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_fulfillment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_hours_approval_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_invoice_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_job_opening_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_order_payment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_order_refund_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_order_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payment_batch_item_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payment_batch_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payment_dispute_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payment_mandate_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payment_refund_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_payroll_run_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_purchase_order_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_purchase_requisition_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_quote_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_return_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_rfq_quote_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_rfq_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_rfq_supplier_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_shift_assignment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_shift_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_shift_swap_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_shipment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_stock_count_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_time_rule_run_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_transfer_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."guard_work_order_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_accounting_entry_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_application_state"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_bank_transaction_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_billing_charge_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_cart_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_contract_obligation_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_contract_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_dispatch_booking_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_employee_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_fulfillment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_hours_approval_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_invoice_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_job_opening_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_order_payment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_order_refund_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_order_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payment_batch_item_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payment_batch_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payment_dispute_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payment_mandate_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payment_refund_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_payroll_run_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_purchase_order_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_purchase_requisition_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_quote_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_return_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_rfq_quote_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_rfq_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_rfq_supplier_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_shift_assignment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_shift_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_shift_swap_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_shipment_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_stock_count_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_time_rule_run_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_transfer_status"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."record_work_order_status"() FROM PUBLIC;
