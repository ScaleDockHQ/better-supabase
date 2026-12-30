SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION api.continue_ai_chat_turn (
  approval_id text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."continue_ai_chat_turn"($1) $function$;

CREATE OR REPLACE FUNCTION api.decide_ai_tool_approvals (
  chat      uuid,
  decisions jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."decide_ai_tool_approvals"($1, $2) $function$;

CREATE OR REPLACE FUNCTION better_supabase.ai_chat_claim_stream (
  chat            uuid,
  stream          text,
  model           text DEFAULT NULL::text,
  message_id      text DEFAULT NULL::text,
  engine          text DEFAULT 'ai-sdk'::text,
  external_run_id text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_run "better_supabase"."ai_runs";
  v_run_id uuid;
  v_displaced jsonb;
begin
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = ai_chat_claim_stream.chat for update;
  if not found then
    raise exception 'No chat %', ai_chat_claim_stream.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if v_chat."active_stream_id" is not null then
    select * into v_run from "better_supabase"."ai_runs" x where x."id" = v_chat."active_run_id";
    if v_chat."active_stream_id" = ai_chat_claim_stream.stream then
      return jsonb_build_object('claimed', true, 'stream_id', v_chat."active_stream_id", 'run_id', v_chat."active_run_id");
    end if;
    if v_run."id" is not null
      and v_run."status" in ('queued', 'running', 'cancel_requested')
      and v_run."started_at" > now() - interval '10 minutes'
      and not exists (
        select 1 from "better_supabase"."streams" so
        where so."id" = v_chat."active_stream_id" and so."closed_at" is not null
      ) then
      return jsonb_build_object('claimed', false, 'stream_id', v_chat."active_stream_id", 'run_id', v_chat."active_run_id");
    end if;
    update "better_supabase"."ai_runs" x set "status" = 'cancelled', "ended_at" = now()
    where x."id" = v_chat."active_run_id" and x."ended_at" is null;
    if found then
      v_displaced := jsonb_build_object('run_id', v_run."id", 'stream_id', v_chat."active_stream_id", 'engine', v_run."engine", 'external_run_id', v_run."external_run_id");
      perform "better_supabase"."stream_cancel"(v_chat."active_stream_id");
    end if;
  end if;
  insert into "better_supabase"."ai_runs" ("tenant_id", "chat_id", "owner_id", "assistant_message_id", "stream_id", "engine", "external_run_id", "model")
  values (v_chat."tenant_id", v_chat."id", v_chat."owner_id", ai_chat_claim_stream.message_id, ai_chat_claim_stream.stream, coalesce(ai_chat_claim_stream.engine, 'ai-sdk'), ai_chat_claim_stream.external_run_id, coalesce(ai_chat_claim_stream.model, v_chat."model"))
  returning "id" into v_run_id;
  update "better_supabase"."ai_chats" x set "active_stream_id" = ai_chat_claim_stream.stream, "active_run_id" = v_run_id, "updated_at" = now()
  where x."id" = v_chat."id";
  perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'stream.started', jsonb_build_object('streamId', ai_chat_claim_stream.stream, 'runId', v_run_id), false);
  return jsonb_build_object('claimed', true, 'stream_id', ai_chat_claim_stream.stream, 'run_id', v_run_id)
    || case when v_displaced is null then '{}'::jsonb else jsonb_build_object('displaced', v_displaced) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.ai_chat_continue_turn (
  run uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_run "better_supabase"."ai_runs";
  v_next "better_supabase"."ai_runs";
  v_chat "better_supabase"."ai_chats";
  v_pending integer;
  v_claim jsonb;
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = ai_chat_continue_turn.run;
  if not found or v_run."chat_id" is null or v_run."external_run_id" is null then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = v_run."chat_id" for update;
  if not found then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  select count(*) into v_pending from "better_supabase"."ai_tool_approvals" x
  where x."run_id" = v_run."id" and x."decision" is null;
  if v_pending > 0 then
    return jsonb_build_object('continued', false, 'reason', 'pending', 'pending', v_pending);
  end if;
  select * into v_next from "better_supabase"."ai_runs" x
  where x."chat_id" = v_run."chat_id"
    and x."engine" = v_run."engine"
    and x."external_run_id" = v_run."external_run_id"
    and x."started_at" > v_run."started_at"
  order by x."started_at" desc
  limit 1;
  if found then
    if v_chat."active_run_id" = v_next."id" and v_next."status" in ('queued', 'running') then
      return jsonb_build_object('continued', true, 'resumed', true, 'chat_id', v_run."chat_id", 'stream_id', v_next."stream_id", 'run_id', v_next."id", 'external_run_id', v_next."external_run_id", 'message_id', v_next."assistant_message_id");
    end if;
    return jsonb_build_object('continued', false, 'reason', 'continued');
  end if;
  -- The approvals of a run are recorded after its pass, so the run that asked
  -- has nothing more to stream even when its release has not arrived yet.
  if v_chat."active_run_id" = v_run."id" then
    update "better_supabase"."ai_chats" x set "active_stream_id" = null, "active_run_id" = null, "updated_at" = now()
    where x."id" = v_chat."id";
    perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'stream.ended', jsonb_build_object('streamId', v_chat."active_stream_id", 'status', 'completed'), false);
  end if;
  v_claim := "better_supabase"."ai_chat_claim_stream"(v_run."chat_id", gen_random_uuid()::text, v_run."model", v_run."assistant_message_id"::text, v_run."engine", v_run."external_run_id");
  if not coalesce((v_claim ->> 'claimed')::boolean, false) then
    return jsonb_build_object('continued', false, 'reason', 'busy');
  end if;
  return jsonb_build_object('continued', true, 'chat_id', v_run."chat_id", 'stream_id', v_claim ->> 'stream_id', 'run_id', v_claim ->> 'run_id', 'external_run_id', v_run."external_run_id", 'message_id', v_run."assistant_message_id")
    || case when v_claim ? 'displaced' then jsonb_build_object('displaced', v_claim -> 'displaced') else '{}'::jsonb end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.claim_ai_chat_stream (
  chat            uuid,
  stream          text,
  model           text DEFAULT NULL::text,
  message_id      text DEFAULT NULL::text,
  engine          text DEFAULT 'ai-sdk'::text,
  external_run_id text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server saves replies' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  return "better_supabase"."ai_chat_claim_stream"(claim_ai_chat_stream.chat, claim_ai_chat_stream.stream, claim_ai_chat_stream.model, claim_ai_chat_stream.message_id, claim_ai_chat_stream.engine, claim_ai_chat_stream.external_run_id);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.continue_ai_chat_turn (
  approval_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."ai_tool_approvals";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = continue_ai_chat_turn.approval_id;
  if not found or v_row."run_id" is null then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  return "better_supabase"."ai_chat_continue_turn"(v_row."run_id");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.decide_ai_tool_approvals (
  chat      uuid,
  decisions jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_item jsonb;
  v_row "better_supabase"."ai_tool_approvals";
  v_rows jsonb := '[]'::jsonb;
  v_run uuid;
  v_turn jsonb := jsonb_build_object('continued', false, 'reason', 'not_durable');
begin
  perform better_supabase.raise_actor_readonly() where not better_supabase.actor_may_write();
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if jsonb_typeof(decide_ai_tool_approvals.decisions) is distinct from 'array' or jsonb_array_length(decide_ai_tool_approvals.decisions) = 0 then
    raise exception 'Expected a list of decisions' using errcode = '22023', hint = 'AI_APPROVAL_INVALID';
  end if;
  perform 1 from "better_supabase"."ai_chats" x where x."id" = decide_ai_tool_approvals.chat for update;
  for v_item in select * from jsonb_array_elements(decide_ai_tool_approvals.decisions) loop
    select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = v_item ->> 'approval_id';
    if not found or v_row."chat_id" is distinct from decide_ai_tool_approvals.chat then
      raise exception 'No approval %', v_item ->> 'approval_id' using errcode = 'P0002', hint = 'AI_APPROVAL_NOT_FOUND';
    end if;
    v_rows := v_rows || jsonb_build_array("better_supabase"."decide_ai_tool_approval"(v_item ->> 'approval_id', (v_item ->> 'approved')::boolean, v_item ->> 'reason'));
    v_run := coalesce(v_run, v_row."run_id");
  end loop;
  if v_run is not null then
    v_turn := "better_supabase"."ai_chat_continue_turn"(v_run);
  end if;
  return v_turn || jsonb_build_object('approvals', v_rows);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.workflow_claim_run_key (
  run_key     text,
  tenant      text     DEFAULT NULL::text,
  stale_after interval DEFAULT '00:05:00'::interval
)
  RETURNS TABLE (
    claimed boolean,
    run_id  text
  )
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  return query
    insert into workflow.workflow_run_keys as k (tenant_id, key) values (coalesce(tenant, ''), run_key)
    on conflict (tenant_id, key) do update set claimed_at = now()
      where k.run_id is null and k.claimed_at < now() - coalesce(stale_after, interval '5 minutes')
    returning true, k.run_id::text;
  if not found then
    return query select false, k.run_id::text from workflow.workflow_run_keys k where k.tenant_id = coalesce(tenant, '') and k.key = run_key;
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.workflow_release_run_key (
  run_key text,
  tenant  text DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  delete from workflow.workflow_run_keys k where k.tenant_id = coalesce(tenant, '') and k.key = run_key and k.run_id is null;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.workflow_set_run_key (
  run_key text,
  run     text,
  tenant  text DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  update workflow.workflow_run_keys k set run_id = run, claimed_at = now() where k.tenant_id = coalesce(tenant, '') and k.key = run_key;
$function$;

REVOKE ALL ON FUNCTION "api"."continue_ai_chat_turn"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."continue_ai_chat_turn"(text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."decide_ai_tool_approvals"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."decide_ai_tool_approvals"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."ai_chat_claim_stream"(uuid, text, text, text, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."ai_chat_continue_turn"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."continue_ai_chat_turn"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."continue_ai_chat_turn"(text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."decide_ai_tool_approvals"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."decide_ai_tool_approvals"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."workflow_claim_run_key"(text, text, interval) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."workflow_claim_run_key"(text, text, interval) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."workflow_release_run_key"(text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."workflow_release_run_key"(text, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."workflow_set_run_key"(text, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."workflow_set_run_key"(text, text, text) TO "service_role";
