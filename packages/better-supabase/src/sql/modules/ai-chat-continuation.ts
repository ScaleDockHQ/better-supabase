import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import {
  actorApprovalForbidden,
  raise,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { asText } from "./ai-chat-tables.ts";
import { READ_ONLY_GUARD } from "./drive-kit.ts";

/**
 * The functions that continue a durable turn once its approvals are decided:
 * the internal claim, the batch decision and the server's call for a decision
 * made elsewhere. They go between `decide_ai_tool_approval`, which they call,
 * and the readers of the approvals.
 */
export function turnContinuation(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const ch = names.c.chats;
  const a = names.c.approvals;
  const r = names.c.runs;

  const serviceOnly = raise(
    "Only the server records this",
    "42501",
    "AI_CHAT_FORBIDDEN",
  );

  return `-- Claims the next segment of a durable turn once none of the approvals of
-- the run that asked for them is pending; the decision functions call it
-- after their own checks. It locks the chat row first, so the decision that
-- settles a turn is also the one that claims it and a second caller sees the
-- claim. Returns { continued, chat_id, stream_id, run_id, external_run_id,
-- message_id } and, when the claim took over a stream, displaced; resumed is
-- true for a segment an earlier call claimed and that still holds the chat.
-- Without a claim it returns { continued: false, reason }: pending (with the
-- count), not_durable, continued (a later segment ran) or busy. It runs as
-- its caller, which is one of this block's definer functions.
create or replace function ${fn("ai_chat_continue_turn")}(run uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run ${t.runs};
  v_next ${t.runs};
  v_chat ${t.chats};
  v_pending integer;
  v_claim jsonb;
begin
  select * into v_run from ${t.runs} x where x.${r.id} = ai_chat_continue_turn.run;
  if not found or v_run.${r.chat} is null or v_run.${r.externalRun} is null then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  ${loadRecordUnguarded(`select * into v_chat from ${t.chats} x where x.${ch.id} = v_run.${r.chat} for update;`, "return jsonb_build_object('continued', false, 'reason', 'not_durable');", "internal function")}
  select count(*) into v_pending from ${t.approvals} x
  where x.${a.run} = v_run.${r.id} and x.${a.decision} is null;
  if v_pending > 0 then
    return jsonb_build_object('continued', false, 'reason', 'pending', 'pending', v_pending);
  end if;
  select * into v_next from ${t.runs} x
  where x.${r.chat} = v_run.${r.chat}
    and x.${r.engine} = v_run.${r.engine}
    and x.${r.externalRun} = v_run.${r.externalRun}
    and x.${r.startedAt} > v_run.${r.startedAt}
  order by x.${r.startedAt} desc
  limit 1;
  if found then
    if v_chat.${ch.activeRun} = v_next.${r.id} and ${asText(ctx, "runs", `v_next.${r.status}`)} in ('queued', 'running') then
      return jsonb_build_object('continued', true, 'resumed', true, 'chat_id', v_run.${r.chat}, 'stream_id', v_next.${r.stream}, 'run_id', v_next.${r.id}, 'external_run_id', v_next.${r.externalRun}, 'message_id', v_next.${r.message});
    end if;
    return jsonb_build_object('continued', false, 'reason', 'continued');
  end if;
  -- The approvals of a run are recorded after its pass, so the run that asked
  -- has nothing more to stream even when its release has not arrived yet.
  if v_chat.${ch.activeRun} = v_run.${r.id} then
    update ${t.chats} x set ${ch.activeStream} = null, ${ch.activeRun} = null, ${ch.updatedAt} = now()
    where x.${ch.id} = v_chat.${ch.id};
    perform ${fn("ai_chat_notify")}(v_chat.${ch.id}, null, 'stream.ended', jsonb_build_object('streamId', v_chat.${ch.activeStream}, 'status', 'completed'), false);
  end if;
  v_claim := ${fn("ai_chat_claim_stream")}(v_run.${r.chat}, gen_random_uuid()::text, v_run.${r.model}, v_run.${r.message}::text, v_run.${r.engine}, v_run.${r.externalRun});
  if not coalesce((v_claim ->> 'claimed')::boolean, false) then
    return jsonb_build_object('continued', false, 'reason', 'busy');
  end if;
  return jsonb_build_object('continued', true, 'chat_id', v_run.${r.chat}, 'stream_id', v_claim ->> 'stream_id', 'run_id', v_claim ->> 'run_id', 'external_run_id', v_run.${r.externalRun}, 'message_id', v_run.${r.message})
    || case when v_claim ? 'displaced' then jsonb_build_object('displaced', v_claim -> 'displaced') else '{}'::jsonb end;
end;
$$;
revoke execute on function ${fn("ai_chat_continue_turn")}(uuid) from public, anon, authenticated;

-- Approves or denies waiting tool calls of one chat together and, when that
-- settles a durable turn, claims its next segment in the same transaction.
-- decisions is a list of { approval_id, approved, reason }. Each one is
-- checked as decide_ai_tool_approval checks it, and one that fails undoes
-- all. The chat row is locked before the first decision, so two calls run one
-- after the other. Returns what ai_chat_continue_turn returns, with approvals:
-- the decided rows.
create or replace function ${fn("decide_ai_tool_approvals")}(chat uuid, decisions jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_item jsonb;
  v_row ${t.approvals};
  v_rows jsonb := '[]'::jsonb;
  v_run uuid;
  v_turn jsonb := jsonb_build_object('continued', false, 'reason', 'not_durable');
begin
  ${READ_ONLY_GUARD}
  ${actorApprovalForbidden()}
  if jsonb_typeof(decide_ai_tool_approvals.decisions) is distinct from 'array' or jsonb_array_length(decide_ai_tool_approvals.decisions) = 0 then
    ${raise("Expected a list of decisions", "22023", "AI_APPROVAL_INVALID")}
  end if;
  perform 1 from ${t.chats} x where x.${ch.id} = decide_ai_tool_approvals.chat for update;
  for v_item in select * from jsonb_array_elements(decide_ai_tool_approvals.decisions) loop
    select * into v_row from ${t.approvals} x where x.${a.id} = v_item ->> 'approval_id';
    if not found or v_row.${a.chat} is distinct from decide_ai_tool_approvals.chat then
      ${raise("No approval %", "P0002", "AI_APPROVAL_NOT_FOUND", "v_item ->> 'approval_id'")}
    end if;
    v_rows := v_rows || jsonb_build_array(${fn("decide_ai_tool_approval")}(v_item ->> 'approval_id', (v_item ->> 'approved')::boolean, v_item ->> 'reason'));
    v_run := coalesce(v_run, v_row.${a.run});
  end loop;
  if v_run is not null then
    v_turn := ${fn("ai_chat_continue_turn")}(v_run);
  end if;
  return v_turn || jsonb_build_object('approvals', v_rows);
end;
$$;
${userGrant(`${fn("decide_ai_tool_approvals")}(uuid, jsonb)`)}

-- Claims the next segment of the durable turn an approval belongs to, once
-- none of the turn's approvals is pending (the service role only). The server
-- calls it for a decision made outside decide_ai_tool_approvals, such as one
-- the approvals block applied, which it reads from the
-- ai_tool_approval.decided event. Returns what ai_chat_continue_turn returns.
create or replace function ${fn("continue_ai_chat_turn")}(approval_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t.approvals};
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  select * into v_row from ${t.approvals} x where x.${a.id} = continue_ai_chat_turn.approval_id;
  if not found or v_row.${a.run} is null then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  return ${fn("ai_chat_continue_turn")}(v_row.${a.run});
end;
$$;
${serviceGrant(`${fn("continue_ai_chat_turn")}(text)`)}`;
}
