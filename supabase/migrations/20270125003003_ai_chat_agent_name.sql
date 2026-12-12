SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.get_ai_run (
  run uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_run "better_supabase"."ai_runs";
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = get_ai_run.run;
  if not found or not (
    coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or v_run."owner_id" = (select auth.uid())
    or (v_run."chat_id" is not null and "better_supabase"."ai_chat_can_read"(v_run."chat_id"))
  ) then
    raise exception 'No run %', get_ai_run.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_run."id", 'chat_id', v_run."chat_id", 'owner_id', v_run."owner_id", 'assistant_message_id', v_run."assistant_message_id", 'stream_id', v_run."stream_id", 'engine', v_run."engine", 'external_run_id', v_run."external_run_id", 'organization_id', v_run."tenant_id", 'model', v_run."model", 'status', v_run."status", 'usage', v_run."usage", 'provider', v_run."provider", 'response_model', v_run."response_model", 'finish_reason', v_run."finish_reason", 'input_tokens', v_run."input_tokens", 'output_tokens', v_run."output_tokens", 'cache_read_tokens', v_run."cache_read_tokens", 'cache_write_tokens', v_run."cache_write_tokens", 'reasoning_tokens', v_run."reasoning_tokens", 'cost_micro_usd', v_run."cost_micro_usd", 'error', v_run."error", 'started_at', v_run."started_at", 'ended_at', v_run."ended_at", 'parent_run_id', v_run."parent_run_id", 'actor_kind', v_run."actor_kind", 'actor_id', v_run."actor_id", 'agent_id', v_run."agent_id", 'agent_name', (select ag."name" from "better_supabase"."agents" ag where ag."id" = (case when v_run."agent_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_run."agent_id"::uuid end) and ag."tenant_id" = v_run."tenant_id"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_ai_runs (
  chat   uuid    DEFAULT NULL::uuid,
  active boolean DEFAULT NULL::boolean,
  size   integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if list_ai_runs.chat is not null and not "better_supabase"."ai_chat_can_read"(list_ai_runs.chat) then
    raise exception 'No chat %', list_ai_runs.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'chat_id', y."chat_id", 'owner_id', y."owner_id", 'assistant_message_id', y."assistant_message_id", 'stream_id', y."stream_id", 'engine', y."engine", 'external_run_id', y."external_run_id", 'organization_id', y."tenant_id", 'model', y."model", 'status', y."status", 'usage', y."usage", 'provider', y."provider", 'response_model', y."response_model", 'finish_reason', y."finish_reason", 'input_tokens', y."input_tokens", 'output_tokens', y."output_tokens", 'cache_read_tokens', y."cache_read_tokens", 'cache_write_tokens', y."cache_write_tokens", 'reasoning_tokens', y."reasoning_tokens", 'cost_micro_usd', y."cost_micro_usd", 'error', y."error", 'started_at', y."started_at", 'ended_at', y."ended_at", 'parent_run_id', y."parent_run_id", 'actor_kind', y."actor_kind", 'actor_id', y."actor_id", 'agent_id', y."agent_id", 'agent_name', (select ag."name" from "better_supabase"."agents" ag where ag."id" = (case when y."agent_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then y."agent_id"::uuid end) and ag."tenant_id" = y."tenant_id")) order by y."started_at" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."ai_runs" x
      where (
          case when list_ai_runs.chat is not null then x."chat_id" = list_ai_runs.chat
          else coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or x."owner_id" = (select auth.uid()) end
        )
        and (
          list_ai_runs.active is null
          or (x."status" in ('queued', 'running', 'cancel_requested')) = list_ai_runs.active
        )
      order by x."started_at" desc
      limit least(greatest(coalesce(list_ai_runs.size, 50), 1), 200)
    ) y
  );
end;
$function$;
