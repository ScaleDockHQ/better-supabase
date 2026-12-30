SET local check_function_bodies = off;

-- Records several waiting tool calls of a chat in one transaction (the service
-- role only). Each entry has the shape of record_ai_tool_approval; a retry
-- returns the stored rows in the same order.
create or replace function "better_supabase"."record_ai_tool_approvals" (
  chat      uuid,
  approvals jsonb
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_item jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if jsonb_typeof(record_ai_tool_approvals.approvals) is distinct from 'array' then
    raise exception 'Expected an array of approvals' using errcode = '22023', hint = 'AI_APPROVAL_INVALID';
  end if;
  if jsonb_array_length(record_ai_tool_approvals.approvals) = 0 then
    return '[]'::jsonb;
  end if;
  for v_item in select * from jsonb_array_elements(record_ai_tool_approvals.approvals) loop
    v_out := v_out || jsonb_build_array("better_supabase"."record_ai_tool_approval"(record_ai_tool_approvals.chat, v_item));
  end loop;
  return v_out;
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_tool_approvals"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_tool_approvals"(uuid, jsonb) to service_role;

create or replace function "api"."record_ai_tool_approvals" (
  chat      uuid,
  approvals jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_tool_approvals"($1, $2) $$;

revoke execute
  on function "api"."record_ai_tool_approvals"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."record_ai_tool_approvals"(uuid, jsonb) to service_role;
